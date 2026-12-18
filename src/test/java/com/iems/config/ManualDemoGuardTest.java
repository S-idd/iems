package com.iems.config;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import org.junit.jupiter.api.Test;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.WebApplicationType;
import org.springframework.context.annotation.Configuration;
import org.springframework.mock.env.MockEnvironment;

class ManualDemoGuardTest {

    private static MockEnvironment env(String address, String... profiles) {
        MockEnvironment env = new MockEnvironment();
        env.setActiveProfiles(profiles);
        if (address != null) {
            env.setProperty("server.address", address);
        }
        return env;
    }

    @Test
    void loopbackWithTheDemoProfilesStarts() {
        assertThatCode(() -> ManualDemoGuard.verify(env("127.0.0.1", "manual-demo", "db-demo", "db-sqlite")))
                .doesNotThrowAnyException();
        assertThatCode(() -> ManualDemoGuard.verify(env("::1", "manual-demo"))).doesNotThrowAnyException();
        assertThatCode(() -> ManualDemoGuard.verify(env("localhost", "manual-demo"))).doesNotThrowAnyException();
    }

    @Test
    void nonLoopbackAddressFails() {
        assertThatThrownBy(() -> ManualDemoGuard.verify(env("0.0.0.0", "manual-demo", "db-demo", "db-sqlite")))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("loopback");
        assertThatThrownBy(() -> ManualDemoGuard.verify(env("192.168.1.20", "manual-demo")))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("192.168.1.20");
    }

    @Test
    void missingAddressFails() {
        assertThatThrownBy(() -> ManualDemoGuard.verify(env(null, "manual-demo")))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("all interfaces");
    }

    @Test
    void anotherProfileFails() {
        assertThatThrownBy(() -> ManualDemoGuard.verify(env("127.0.0.1", "manual-demo", "db-demo", "prod")))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("[prod]");
    }

    @Test
    void withoutTheDemoProfileNothingIsChecked() {
        assertThatCode(() -> ManualDemoGuard.verify(env("0.0.0.0", "db-demo", "prod"))).doesNotThrowAnyException();
    }

    /** The real startup path: spring.factories, the profile group and the profile file. */
    @Test
    void realStartupLoadsTheGroupAndFailsOnANonLoopbackAddress() {
        var app = new SpringApplication(Empty.class);
        app.setWebApplicationType(WebApplicationType.NONE);
        assertThatThrownBy(() -> app.run("--spring.profiles.active=manual-demo", "--server.address=0.0.0.0"))
                .isInstanceOf(IllegalStateException.class).hasMessageContaining("loopback");
    }

    @Test
    void theProfileFileLoadsTheGroupAndLoopbackAddress() {
        var app = new SpringApplication(Empty.class);
        app.setWebApplicationType(WebApplicationType.NONE);
        try (var ctx = app.run("--spring.profiles.active=manual-demo")) {
            assertThat(ctx.getEnvironment().getActiveProfiles()).contains("manual-demo", "db-demo", "db-sqlite");
            assertThat(ctx.getEnvironment().getProperty("server.address")).isEqualTo("127.0.0.1");
            assertThat(ctx.getEnvironment().getProperty("server.port")).isEqualTo("8080");
            assertThat(ctx.getEnvironment().getProperty("app.jwt.secret")).contains("local-demo-only");
        }
    }

    @Configuration(proxyBeanMethods = false)
    static class Empty {
    }
}
