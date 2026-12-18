package com.iems.service;

import com.iems.kafka.model.ScholarshipEvent;

/**
 * Publishes the APPLIED event of a new scholarship application. In a build with -Pdcg the DCG
 * runtime guard (ScholarshipAppliedEventBoundary, src/dcg/java) validates the event first.
 */
public interface ScholarshipAppliedPublisher {
    void publish(ScholarshipEvent event);
}
