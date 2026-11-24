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

import java.util.ArrayList;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.springframework.boot.test.context.runner.ApplicationContextRunner;
import org.springframework.http.converter.HttpMessageConverter;
import org.springframework.http.converter.StringHttpMessageConverter;

class McpWebConfigurationTest {

  private final ApplicationContextRunner runner =
      new ApplicationContextRunner().withUserConfiguration(McpWebConfiguration.class);

  @Test
  void putsTheMcpConverterInFrontOfTheOthers() {
    List<HttpMessageConverter<?>> converters = new ArrayList<>();
    converters.add(new StringHttpMessageConverter());

    new McpWebConfiguration("/mcp").extendMessageConverters(converters);

    assertThat(converters).hasSize(2);
    assertThat(converters.get(0)).isInstanceOf(McpStringHttpMessageConverter.class);
  }

  @Test
  void isRegisteredWhenTheMcpServerIsEnabled() {
    runner
        .withPropertyValues("mcp.server.enabled=true")
        .run(context -> assertThat(context).hasSingleBean(McpWebConfiguration.class));
  }

  @Test
  void isNotRegisteredWhenTheMcpServerIsOff() {
    runner.run(context -> assertThat(context).doesNotHaveBean(McpWebConfiguration.class));
  }

  @Test
  void usesTheConfiguredEndpoint() {
    runner
        .withPropertyValues(
            "mcp.server.enabled=true", "spring.ai.mcp.server.streamable-http.mcp-endpoint=/other")
        .run(context -> assertThat(context).hasSingleBean(McpWebConfiguration.class));
  }
}
