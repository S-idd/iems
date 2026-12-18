package com.iems.config;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.Arrays;
import java.util.List;
import java.util.Set;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.env.EnvironmentPostProcessor;
import org.springframework.core.Ordered;
import org.springframework.core.env.ConfigurableEnvironment;

/**
 * The manual-demo profile carries fake, public values (JWT secret, demo admin password). This guard
 * makes sure they can only ever serve a local demo: when manual-demo is active, startup fails unless
 * the server listens on a loopback address and no profile other than manual-demo, db-demo and
 * db-sqlite is active.
 *
 * <p>It runs as an EnvironmentPostProcessor, after the config files are loaded (so profile groups and
 * every property source, including command-line arguments and environment variables, are visible)
 * and before the web server binds a port. Registered in META-INF/spring.factories.
 */
public class ManualDemoGuard implements EnvironmentPostProcessor, Ordered {

    static final String PROFILE = "manual-demo";
    static final Set<String> ALLOWED_PROFILES = Set.of(PROFILE, "db-demo", "db-sqlite");

    @Override
    public void postProcessEnvironment(ConfigurableEnvironment env, SpringApplication application) {
        verify(env);
    }

    static void verify(ConfigurableEnvironment env) {
        List<String> active = Arrays.asList(env.getActiveProfiles());
        if (!active.contains(PROFILE)) {
            return;
        }
        List<String> others = active.stream().filter(p -> !ALLOWED_PROFILES.contains(p)).toList();
        if (!others.isEmpty()) {
            throw new IllegalStateException("The manual-demo profile (local demo values only) cannot run "
                    + "together with other profiles: " + others + ". Allowed: " + ALLOWED_PROFILES + ".");
        }
        String address = env.getProperty("server.address");
        if (address == null || address.isBlank() || !isLoopback(address.trim())) {
            throw new IllegalStateException("The manual-demo profile (local demo values only) must listen "
                    + "on a loopback address such as 127.0.0.1; server.address is "
                    + (address == null || address.isBlank() ? "not set (all interfaces)" : address) + ".");
        }
    }

    private static boolean isLoopback(String address) {
        try {
            InetAddress[] all = InetAddress.getAllByName(address);
            return all.length > 0 && Arrays.stream(all).allMatch(InetAddress::isLoopbackAddress);
        } catch (UnknownHostException e) {
            return false;
        }
    }

    @Override
    public int getOrder() {
        // After ConfigDataEnvironmentPostProcessor, so the profile groups are expanded.
        return Ordered.LOWEST_PRECEDENCE;
    }
}
