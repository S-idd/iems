package com.iems.dcg.validation;

import com.iems.kafka.IemsEventJson;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.ideas.contracts.starter.ContractPayloadValidator;
import com.ideas.contracts.starter.ContractValidationProperties;
import com.iems.kafka.model.ScholarshipEvent;
import com.iems.service.EventPublisherService;
import com.iems.service.ScholarshipAppliedPublisher;
import org.springframework.stereotype.Component;

/**
 * Validates the real APPLIED event immediately before the existing IEMS publisher.
 * Only in builds with -Pdcg (src/dcg/java); without DCG, DirectScholarshipAppliedPublisher is used.
 */
@Component
public class ScholarshipAppliedEventBoundary implements ScholarshipAppliedPublisher {
    public static final String CONTRACT_ID = "iems.scholarship.applied";
    // v2 adds the optional "purpose": a non-empty string when present. DCG checks v1 -> v2 as
    // BACKWARD compatible. IEMS always writes the field, so a request that loses it ("purpose"
    // renamed by a client) produces "purpose": null and is rejected before anything is published.
    public static final String VERSION = "v2";

    private final ContractPayloadValidator validator;
    private final ContractValidationProperties properties;
    private final ObjectMapper mapper;
    private final EventPublisherService publisher;

    public ScholarshipAppliedEventBoundary(ContractPayloadValidator validator,
                                            ContractValidationProperties properties,
                                            EventPublisherService publisher) {
        this.validator = validator;
        this.properties = properties;
        this.mapper = IemsEventJson.mapper();
        this.publisher = publisher;
    }

    @Override
    public void publish(ScholarshipEvent event) {
        JsonNode serialized = mapper.valueToTree(event);
        publishSerialized(serialized, () -> publisher.publishScholarshipEvent(event));
    }

    // The same serialized boundary is exercised with malformed JSON in tests. A typed
    // ScholarshipEvent cannot hold a string in its BigDecimal amount field.
    void publishSerialized(JsonNode serialized, Runnable publishAction) {
        if (properties.isEnabled()) {
            validator.validate(CONTRACT_ID, VERSION, serialized);
        }
        publishAction.run();
    }
}
