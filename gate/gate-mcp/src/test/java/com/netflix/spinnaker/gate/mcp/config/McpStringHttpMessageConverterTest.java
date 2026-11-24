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

package com.netflix.spinnaker.gate.mcp.config;

import static org.assertj.core.api.Assertions.assertThat;

import java.util.List;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.http.MediaType;
import org.springframework.http.converter.HttpMessageConverter;
import org.springframework.http.converter.StringHttpMessageConverter;
import org.springframework.http.converter.json.MappingJackson2HttpMessageConverter;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;
import org.springframework.web.servlet.function.ServerResponse;

class McpStringHttpMessageConverterTest {

  private static final String REPLY = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}";

  private final McpStringHttpMessageConverter converter = new McpStringHttpMessageConverter("/mcp");

  @AfterEach
  void clearRequest() {
    RequestContextHolder.resetRequestAttributes();
  }

  @Test
  void writesStringsOfTheMcpEndpoint() {
    bindRequest("/mcp");

    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isTrue();
  }

  @Test
  void leavesStringsOfOtherEndpointsToTheirConverters() {
    bindRequest("/applications");

    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isFalse();
  }

  @Test
  void leavesStringsAloneOutsideARequest() {
    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isFalse();
  }

  @Test
  void ignoresPathsThatOnlyStartWithTheEndpoint() {
    bindRequest("/mcp-other");

    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isFalse();
  }

  @Test
  void matchesThePathTheRouterMatches() {
    bindRequest("/mcp;jsessionid=1");
    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isTrue();

    bindRequest("/m%63p");
    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isTrue();
  }

  @Test
  void matchesBehindAContextPath() {
    MockHttpServletRequest request = new MockHttpServletRequest("POST", "/gate/mcp");
    request.setContextPath("/gate");
    RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));

    assertThat(converter.canWrite(String.class, MediaType.APPLICATION_JSON)).isTrue();
  }

  @Test
  void onlyWritesStrings() {
    bindRequest("/mcp");

    assertThat(converter.canWrite(Object.class, MediaType.APPLICATION_JSON)).isFalse();
  }

  @Test
  void neverReads() {
    bindRequest("/mcp");

    assertThat(converter.canRead(String.class, MediaType.APPLICATION_JSON)).isFalse();
  }

  @Test
  void jsonConverterAloneQuotesTheReply() throws Exception {
    MockHttpServletRequest request = bindRequest("/mcp");

    String body = write(request, List.of(new MappingJackson2HttpMessageConverter()));

    assertThat(body).isEqualTo(quoted(REPLY));
  }

  @Test
  void replyOfTheMcpEndpointIsWrittenAsIsAheadOfAJsonConverter() throws Exception {
    MockHttpServletRequest request = bindRequest("/mcp");

    String body =
        write(
            request,
            List.of(
                converter,
                new MappingJackson2HttpMessageConverter(),
                new StringHttpMessageConverter()));

    assertThat(body).isEqualTo(REPLY);
  }

  @Test
  void stringOfAnotherEndpointStaysWithTheJsonConverter() throws Exception {
    MockHttpServletRequest request = bindRequest("/applications");

    String body =
        write(
            request,
            List.of(
                converter,
                new MappingJackson2HttpMessageConverter(),
                new StringHttpMessageConverter()));

    assertThat(body).isEqualTo(quoted(REPLY));
  }

  private static MockHttpServletRequest bindRequest(String path) {
    MockHttpServletRequest request = new MockHttpServletRequest("POST", path);
    RequestContextHolder.setRequestAttributes(new ServletRequestAttributes(request));
    return request;
  }

  private static String write(
      MockHttpServletRequest request, List<HttpMessageConverter<?>> converters) throws Exception {
    MockHttpServletResponse response = new MockHttpServletResponse();
    ServerResponse.ok()
        .contentType(MediaType.APPLICATION_JSON)
        .body(REPLY)
        .writeTo(request, response, () -> converters);
    return response.getContentAsString();
  }

  private static String quoted(String json) {
    return "\"" + json.replace("\"", "\\\"") + "\"";
  }
}
