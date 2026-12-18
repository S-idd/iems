package com.iems.service;

import com.iems.kafka.model.ScholarshipEvent;
import org.springframework.boot.autoconfigure.condition.ConditionalOnMissingClass;
import org.springframework.stereotype.Component;

/**
 * The build without DCG (no -Pdcg): the APPLIED event goes straight to the publisher and nothing
 * checks it. With -Pdcg the DCG starter is on the classpath and ScholarshipAppliedEventBoundary
 * takes this bean's place.
 */
@Component
@ConditionalOnMissingClass("com.ideas.contracts.starter.ContractPayloadValidator")
public class DirectScholarshipAppliedPublisher implements ScholarshipAppliedPublisher {
    private final EventPublisherService publisher;

    public DirectScholarshipAppliedPublisher(EventPublisherService publisher) {
        this.publisher = publisher;
    }

    @Override
    public void publish(ScholarshipEvent event) {
        publisher.publishScholarshipEvent(event);
    }
}
