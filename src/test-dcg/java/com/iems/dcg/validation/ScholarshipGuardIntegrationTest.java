package com.iems.dcg.validation;

import com.iems.kafka.IemsEventJson;
import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import com.ideas.contracts.starter.ContractPayloadValidator;
import com.ideas.contracts.starter.ContractValidationProperties;
import com.iems.controller.ScholarshipController;
import com.iems.exception.GlobalExceptionHandler;
import com.iems.model.entity.StudentProfile;
import com.iems.model.entity.User;
import com.iems.model.enums.UserRole;
import com.iems.rabbit.producer.TaskProducer;
import com.iems.repository.ScholarshipRepository;
import com.iems.repository.StudentRepository;
import com.iems.repository.UserRepository;
import com.iems.security.UserPrincipal;
import com.iems.service.EventPublisherService;
import com.iems.service.ScholarshipService;
import java.nio.file.Path;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.orm.jpa.DataJpaTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.mock.mockito.MockBean;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Import;
import org.springframework.http.MediaType;
import org.springframework.security.authentication.UsernamePasswordAuthenticationToken;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.web.method.annotation.AuthenticationPrincipalArgumentResolver;
import org.springframework.test.util.ReflectionTestUtils;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

/**
 * POST /api/scholarships through the real controller, service, DCG runtime guard (contract
 * iems.scholarship.applied v2) and GlobalExceptionHandler, on embedded H2. Not wrapped in a test
 * transaction, so the service's own @Transactional commits or rolls back for real.
 */
@DataJpaTest(properties = {"spring.flyway.enabled=false", "spring.jpa.hibernate.ddl-auto=create-drop",
        "spring.sql.init.mode=never", "spring.jpa.database-platform=org.hibernate.dialect.H2Dialect",
        "spring.test.database.replace=any",
        // application.properties binds these onto the ContractValidationProperties bean below
        "contract.validation.enabled=true", "contract.validation.contracts-root=runtime-contracts"})
@Import({ScholarshipService.class, ScholarshipGuardIntegrationTest.GuardConfig.class})
@Transactional(propagation = Propagation.NOT_SUPPORTED)
class ScholarshipGuardIntegrationTest {
    private static final String CONTRACTS = Path.of("runtime-contracts").toAbsolutePath().toString();

    @TestConfiguration
    static class GuardConfig {
        @Bean
        ContractValidationProperties contractValidationProperties() {
            ContractValidationProperties properties = new ContractValidationProperties();
            properties.setEnabled(true);
            properties.setContractsRoot(CONTRACTS);
            return properties;
        }

        @Bean
        ScholarshipAppliedEventBoundary scholarshipAppliedEventBoundary(
                ContractValidationProperties properties, EventPublisherService publisher) {
            return new ScholarshipAppliedEventBoundary(
                    new ContractPayloadValidator(CONTRACTS, IemsEventJson.mapper()), properties, publisher);
        }
    }

    @MockBean EventPublisherService publisher;
    @MockBean TaskProducer taskProducer;
    @Autowired ScholarshipService service;
    @Autowired ScholarshipRepository scholarships;
    @Autowired StudentRepository students;
    @Autowired UserRepository users;
    MockMvc mvc;
    long studentId;

    @BeforeEach
    void setUp() {
        User user = new User("guard-student", "{noop}unused", "guard-student@example.test", UserRole.STUDENT);
        user.setFirstName("Demo");
        user.setLastName("Student");
        user = users.saveAndFlush(user);
        StudentProfile profile = students.saveAndFlush(new StudentProfile(user, "NGUARD1"));
        studentId = profile.getId();
        UserPrincipal principal = new UserPrincipal(user.getId(), user.getUsername(), user.getEmail(), "",
                java.util.List.of(new SimpleGrantedAuthority("ROLE_STUDENT")), true);
        SecurityContextHolder.getContext().setAuthentication(
                new UsernamePasswordAuthenticationToken(principal, null, principal.getAuthorities()));
        ScholarshipController controller = new ScholarshipController();
        ReflectionTestUtils.setField(controller, "scholarshipService", service);
        mvc = MockMvcBuilders.standaloneSetup(controller)
                .setControllerAdvice(new ContractPayloadExceptionHandler(), new GlobalExceptionHandler())
                .setCustomArgumentResolvers(new AuthenticationPrincipalArgumentResolver()).build();
    }

    @AfterEach
    void tearDown() {
        SecurityContextHolder.clearContext();
        scholarships.deleteAll();
        students.deleteAll();
        users.deleteAll();
    }

    private String body(String purposeMember) {
        return "{\"scholarshipName\":\"Access Fund\",\"studentId\":" + studentId
                + ",\"amountRequested\":5000" + purposeMember + "}";
    }

    private org.springframework.test.web.servlet.ResultActions apply(String json) throws Exception {
        return mvc.perform(post("/api/scholarships").contentType(MediaType.APPLICATION_JSON).content(json));
    }

    @Test
    void validApplicationIsSavedAndPublished() throws Exception {
        apply(body(",\"purpose\":\"Assistive equipment\"")).andExpect(status().isOk())
                .andExpect(jsonPath("$.status").value("PENDING"))
                .andExpect(jsonPath("$.purpose").value("Assistive equipment"));
        assertThat(scholarships.count()).isEqualTo(1);
        org.mockito.Mockito.verify(publisher).publishScholarshipEvent(org.mockito.ArgumentMatchers.any());
    }

    @Test
    void renamedPurposeIsRejectedWith422AndTheRowIsRolledBack() throws Exception {
        apply(body(",\"reason\":\"Assistive equipment\"")).andExpect(status().isUnprocessableEntity())
                .andExpect(jsonPath("$.code").value("CONTRACT_PAYLOAD_INVALID"))
                .andExpect(jsonPath("$.contract").value("iems.scholarship.applied v2"))
                .andExpect(jsonPath("$.field").value("$.purpose"))
                .andExpect(jsonPath("$.reason").value(org.hamcrest.Matchers.containsString("null")));
        assertThat(scholarships.count()).isZero();
        org.mockito.Mockito.verifyNoInteractions(publisher);
    }

    @Test
    void emptyPurposeIsRejectedWith422AndTheRowIsRolledBack() throws Exception {
        apply(body(",\"purpose\":\"\"")).andExpect(status().isUnprocessableEntity())
                .andExpect(jsonPath("$.field").value("$.purpose"));
        assertThat(scholarships.count()).isZero();
        org.mockito.Mockito.verifyNoInteractions(publisher);
    }
}
