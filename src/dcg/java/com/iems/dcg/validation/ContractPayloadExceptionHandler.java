package com.iems.dcg.validation;

import com.ideas.contracts.starter.ContractPayloadValidationException;
import java.time.LocalDateTime;
import java.util.Map;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;
import org.springframework.web.context.request.WebRequest;

/**
 * Only in builds with -Pdcg (src/dcg/java). Ordered before GlobalExceptionHandler: its
 * Exception.class handler matches ContractPayloadValidationException too and would answer 500.
 */
@RestControllerAdvice
@Order(Ordered.HIGHEST_PRECEDENCE)
public class ContractPayloadExceptionHandler {
    private static final Logger logger = LoggerFactory.getLogger(ContractPayloadExceptionHandler.class);

    /**
     * The DCG runtime guard (ScholarshipAppliedEventBoundary) refused an event that does not match its
     * contract. The exception leaves the @Transactional service method, so nothing is saved.
     * 422 with the contract message ("$.purpose: null found, string expected") split into field and
     * reason, and one WARN line without a stack trace.
     */
    @ExceptionHandler(ContractPayloadValidationException.class)
    public ResponseEntity<Map<String, Object>> handleContractPayloadInvalid(
            ContractPayloadValidationException ex, WebRequest request) {
        String message = ex.getMessage() == null ? "" : ex.getMessage();
        String first = message.split(";", 2)[0].trim();
        int colon = first.indexOf(": ");
        String field = colon > 0 ? first.substring(0, colon) : "";
        String reason = colon > 0 ? first.substring(colon + 2) : first;
        String path = request.getDescription(false);
        logger.warn("DCG runtime guard rejected {}: contract {} {}: {}", path,
                ScholarshipAppliedEventBoundary.CONTRACT_ID,
                ScholarshipAppliedEventBoundary.VERSION, message);
        Map<String, Object> body = new java.util.LinkedHashMap<>();
        body.put("status", HttpStatus.UNPROCESSABLE_ENTITY.value());
        body.put("code", "CONTRACT_PAYLOAD_INVALID");
        body.put("contract", ScholarshipAppliedEventBoundary.CONTRACT_ID + " "
                + ScholarshipAppliedEventBoundary.VERSION);
        body.put("field", field);
        body.put("reason", reason);
        body.put("message", message);
        body.put("timestamp", LocalDateTime.now().toString());
        body.put("path", path);
        return ResponseEntity.status(HttpStatus.UNPROCESSABLE_ENTITY).body(body);
    }
}
