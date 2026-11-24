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

import jakarta.servlet.http.HttpServletRequest;
import java.io.IOException;
import org.springframework.http.HttpInputMessage;
import org.springframework.http.MediaType;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.http.converter.StringHttpMessageConverter;
import org.springframework.web.context.request.RequestAttributes;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;
import org.springframework.web.util.UrlPathHelper;

/**
 * Writes {@code String} response bodies as they are, but only for the MCP endpoint.
 *
 * <p>The MCP SDK's stateless transport serializes the JSON-RPC reply itself and hands the resulting
 * {@code String} to {@code ServerResponse.body(...)}. Gate registers its own JSON converter ahead
 * of the {@link StringHttpMessageConverter}, and that converter claims {@code String} too, so it
 * writes the reply a second time as a JSON string literal ({@code "{\"jsonrpc\":...}"}). MCP
 * clients reject that: they expect a JSON object.
 *
 * <p>Only responses to the MCP endpoint are affected, because other Gate endpoints that return a
 * {@code String} have always been written by the JSON converter. That includes the SDK's plain-text
 * error replies on the endpoint, which are now written as they are in every transport mode. This
 * converter never reads.
 */
public class McpStringHttpMessageConverter extends StringHttpMessageConverter {

  /** Strips the context path and path parameters and decodes the path, as the router does. */
  private static final UrlPathHelper PATHS = new UrlPathHelper();

  private final String mcpEndpoint;

  public McpStringHttpMessageConverter(String mcpEndpoint) {
    this.mcpEndpoint = mcpEndpoint;
  }

  @Override
  public boolean canRead(Class<?> clazz, MediaType mediaType) {
    return false;
  }

  @Override
  protected String readInternal(Class<? extends String> clazz, HttpInputMessage inputMessage)
      throws IOException, HttpMessageNotReadableException {
    throw new HttpMessageNotReadableException("Only writes MCP responses", inputMessage);
  }

  @Override
  public boolean canWrite(Class<?> clazz, MediaType mediaType) {
    return super.canWrite(clazz, mediaType) && isMcpRequest();
  }

  private boolean isMcpRequest() {
    RequestAttributes attributes = RequestContextHolder.getRequestAttributes();
    if (!(attributes instanceof ServletRequestAttributes servletAttributes)) {
      return false;
    }
    HttpServletRequest request = servletAttributes.getRequest();
    return mcpEndpoint.equals(PATHS.getPathWithinApplication(request));
  }
}
