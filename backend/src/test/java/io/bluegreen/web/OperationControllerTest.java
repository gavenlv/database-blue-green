package io.bluegreen.web;

import com.fasterxml.jackson.databind.json.JsonMapper;
import io.bluegreen.domain.EngineScope;
import io.bluegreen.domain.OperationRecord;
import io.bluegreen.sync.OperationService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.http.MediaType;
import org.springframework.http.converter.json.MappingJackson2HttpMessageConverter;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;

import java.time.Instant;
import java.util.Map;

import static org.mockito.Mockito.when;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@ExtendWith(MockitoExtension.class)
@DisplayName("操作 REST API")
class OperationControllerTest {

    @Mock
    private OperationService operationService;

    private MockMvc mockMvc;

    @BeforeEach
    void setUp() {
        JsonMapper mapper = JsonMapper.builder().findAndAddModules().build();
        mockMvc = MockMvcBuilders
                .standaloneSetup(new OperationController(operationService))
                .setControllerAdvice(new ApiExceptionHandler())
                .setMessageConverters(new MappingJackson2HttpMessageConverter(mapper))
                .build();
    }

    @Test
    @DisplayName("POST /api/operations/backfill 缺省参数应使用 500 / 50000")
    void shouldUseDefaultBatchSizes() throws Exception {
        when(operationService.backfill(EngineScope.ALL, 500, 50_000))
                .thenReturn(record("BACKFILL", "SUCCEEDED"));

        mockMvc.perform(post("/api/operations/backfill")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{}"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.type").value("BACKFILL"))
                .andExpect(jsonPath("$.status").value("SUCCEEDED"));
    }

    @Test
    @DisplayName("非法批次大小应返回 400")
    void shouldRejectInvalidBatchSize() throws Exception {
        mockMvc.perform(post("/api/operations/backfill")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"batchSize\":0}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.title").value("参数不合法"));
    }

    @Test
    @DisplayName("非法切换目标应返回 400")
    void shouldRejectInvalidTarget() throws Exception {
        mockMvc.perform(post("/api/operations/switch")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content("{\"target\":\"purple\"}"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.title").value("参数不合法"));
    }

    private OperationRecord record(String type, String status) {
        Instant now = Instant.now();
        return new OperationRecord(1, type, status, "ALL", "ok", Map.of("pg", Map.of("processed", 500)),
                now, now, 12);
    }
}
