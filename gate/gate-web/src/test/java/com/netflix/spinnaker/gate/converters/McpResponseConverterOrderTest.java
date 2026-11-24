/*
 * Copyright 2026 Spinnaker contributors.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.netflix.spinnaker.gate.converters;

import static org.assertj.core.api.Assertions.assertThat;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.netflix.spinnaker.gate.mcp.config.McpStringHttpMessageConverter;
import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.http.MediaType;
import org.springframework.http.converter.HttpMessageConverter;
import org.springframework.http.converter.StringHttpMessageConverter;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;
import org.springframework.web.servlet.function.ServerResponse;

/**
 * The MCP SDK's stateless transport writes its already-serialized JSON-RPC reply as a {@code
 * String}. With Gate's own {@link JsonHttpMessageConverter} ahead of the string converter, that
 * reply used to come out as a JSON string literal, which MCP clients reject.
 */
class McpResponseConverterOrderTest {

  private static final String REPLY = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}";

  private final JsonHttpMessageConverter gateJson =
      new JsonHttpMessageConverter(new ObjectMapper());

  @AfterEach
  void clearRequest() {
    RequestContextHolder.resetRequestAttributes();
  }

  @Test
  void gateJsonConverterAloneQuotesTheReply() throws Exception {
    assertThat(write("/mcp", List.of(gateJson, new StringHttpMessageConverter())))
        .isEqualTo("\"{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"id\\\":1,\\\"result\\\":{}}\"");
  }

  @Test
  void mcpReplyIsWrittenAsIsWhenTheMcpConverterIsFirst() throws Exception {
    assertThat(
            write(
                "/mcp",
                List.of(
                    new McpStringHttpMessageConverter("/mcp"),
                    gateJson,
                    new StringHttpMessageConverter())))
        .isEqualTo(REPLY);
  }

  @Test
  void otherEndpointsKeepTheirCurrentOutput() throws Exception {
    String withoutMcpConverter =
        write("/applications", List.of(gateJson, new StringHttpMessageConverter()));

    String withMcpConverter =
        write(
            "/applications",
            List.of(
                new McpStringHttpMessageConverter("/mcp"),
                gateJson,
                new StringHttpMessageConverter()));

    assertThat(withMcpConverter).isEqualTo(withoutMcpConverter);
  }

  private static String write(String path, List<HttpMessageConverter<?>> converters)
      throws Exception {
    MockHttpServletRequest request = new MockHttpServletRequest("POST", path);
    RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));
    MockHttpServletResponse response = new MockHttpServletResponse();
    ServerResponse.ok()
        .contentType(MediaType.APPLICATION_JSON)
        .body(REPLY)
        .writeTo(request, response, () -> converters);
    return response.getContentAsString();
  }
}
