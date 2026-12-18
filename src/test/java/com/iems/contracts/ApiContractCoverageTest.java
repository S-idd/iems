package com.iems.contracts;

import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assertions.fail;

import java.io.IOException;
import java.lang.reflect.Method;
import java.lang.reflect.Parameter;
import java.lang.reflect.ParameterizedType;
import java.lang.reflect.Type;
import java.lang.reflect.WildcardType;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.TreeMap;
import java.util.TreeSet;
import java.util.stream.Stream;

import org.junit.jupiter.api.Test;
import org.springframework.context.annotation.ClassPathScanningCandidateComponentProvider;
import org.springframework.core.type.filter.AnnotationTypeFilter;
import org.springframework.data.domain.Page;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import com.fasterxml.jackson.databind.JsonNode;
import com.iems.model.dto.ApiResponse;

/**
 * Every class that crosses the REST API (a {@code @RequestBody} parameter or what a controller
 * returns) must have an approved JSON Schema under {@code api-contracts/<contract-id>/v<N>.json}, so
 * DCG can check it at build time, and a check in the pom's dcg profile (the schema generated from the
 * class against that approved version). A new DTO without both fails this test, and so does a
 * controller that returns an entity or any other type that is not a DTO.
 *
 * <p>Contract id: {@code iems.scholarship.dto} for ScholarshipDto (the first one), otherwise
 * {@code iems.dto.<SimpleClassName>}.
 */
class ApiContractCoverageTest {

    static final String DTO_PACKAGE = "com.iems.model.dto";
    static final Path API_CONTRACTS = Path.of("api-contracts");

    /** Containers: only their type arguments are payload. ApiResponse is the generic envelope. */
    private static final Set<Class<?>> CONTAINERS = Set.of(
            ResponseEntity.class, ApiResponse.class, Page.class, List.class, Set.class,
            Collection.class, Optional.class);

    /** Not schema contracts: scalars, untyped maps and the raw JSON of the DCG webhook. */
    private static final Set<Class<?>> NOT_CONTRACTS = Set.of(
            void.class, Void.class, String.class, Boolean.class, Long.class, Integer.class,
            Double.class, Object.class, Map.class, JsonNode.class);

    static String contractId(Class<?> dto) {
        return dto.getSimpleName().equals("ScholarshipDto")
                ? "iems.scholarship.dto"
                : "iems.dto." + dto.getSimpleName();
    }

    /** DTO class name -> where it is used, for every class that crosses the API. */
    static Map<String, Set<String>> apiClasses() throws ClassNotFoundException {
        var scanner = new ClassPathScanningCandidateComponentProvider(false);
        scanner.addIncludeFilter(new AnnotationTypeFilter(RestController.class));
        Map<String, Set<String>> found = new TreeMap<>();
        List<String> problems = new ArrayList<>();
        for (var bean : scanner.findCandidateComponents("com.iems")) {
            Class<?> controller = Class.forName(bean.getBeanClassName());
            for (Method m : controller.getDeclaredMethods()) {
                if (!isHandler(m)) {
                    continue;
                }
                String where = controller.getSimpleName() + "." + m.getName();
                collect(m.getGenericReturnType(), where + " (returns)", found, problems);
                for (Parameter p : m.getParameters()) {
                    if (p.isAnnotationPresent(RequestBody.class)) {
                        collect(p.getParameterizedType(), where + " (@RequestBody)", found, problems);
                    }
                }
            }
        }
        if (!problems.isEmpty()) {
            fail("Types that cross the API but are not DTOs in " + DTO_PACKAGE + ":\n  "
                    + String.join("\n  ", problems));
        }
        return found;
    }

    private static boolean isHandler(Method m) {
        return Stream.of(m.getAnnotations()).anyMatch(a -> a.annotationType() == RequestMapping.class
                || a.annotationType().isAnnotationPresent(RequestMapping.class));
    }

    private static void collect(Type type, String where, Map<String, Set<String>> found, List<String> problems) {
        if (type instanceof ParameterizedType pt) {
            Class<?> raw = (Class<?>) pt.getRawType();
            if (CONTAINERS.contains(raw)) {
                for (Type arg : pt.getActualTypeArguments()) {
                    collect(arg, where, found, problems);
                }
            } else {
                collect(raw, where, found, problems);
            }
        } else if (type instanceof WildcardType wt) {
            for (Type upper : wt.getUpperBounds()) {
                collect(upper, where, found, problems);
            }
        } else if (type instanceof Class<?> c) {
            if (NOT_CONTRACTS.contains(c) || CONTAINERS.contains(c)) {
                return;
            }
            if (c.getPackageName().equals(DTO_PACKAGE)) {
                found.computeIfAbsent(c.getName(), k -> new TreeSet<>()).add(where);
            } else {
                problems.add(c.getName() + " at " + where);
            }
        } else {
            problems.add(type + " at " + where);
        }
    }

    /** The dcg profile has an execution checking the generated schema of this class. */
    static boolean hasPomCheck(String pom, Class<?> dto) {
        String id = contractId(dto);
        int at = pom.indexOf("<candidateSchema>${dcg.generated.dir}/" + dto.getSimpleName() + ".json</candidateSchema>");
        if (at < 0) {
            return false;
        }
        int start = pom.lastIndexOf("<execution>", at);
        String execution = pom.substring(start, pom.indexOf("</execution>", at));
        return execution.contains("<contractId>" + id + "</contractId>")
                && execution.matches("(?s).*<baseSchema>\\$\\{dcg\\.baseline\\.dir}/api-contracts/"
                        + java.util.regex.Pattern.quote(id) + "/v[0-9]+\\.json</baseSchema>.*");
    }

    static boolean hasApprovedVersion(String contractId) throws IOException {
        Path dir = API_CONTRACTS.resolve(contractId);
        if (!Files.isDirectory(dir)) {
            return false;
        }
        try (Stream<Path> files = Files.list(dir)) {
            return files.anyMatch(f -> f.getFileName().toString().matches("v[0-9]+\\.json"));
        }
    }

    @Test
    void everyClassThatCrossesTheApiHasAnApprovedSchema() throws Exception {
        Map<String, Set<String>> api = apiClasses();
        assertTrue(api.containsKey("com.iems.model.dto.ScholarshipDto"),
                "the controller scan found no ScholarshipDto; the scan itself is broken: " + api.keySet());
        List<String> missing = new ArrayList<>();
        for (var e : api.entrySet()) {
            Class<?> dto = Class.forName(e.getKey());
            if (!hasApprovedVersion(contractId(dto))) {
                missing.add(dto.getSimpleName() + " -> " + API_CONTRACTS.resolve(contractId(dto)) + "/v1.json"
                        + "   used by " + e.getValue());
            }
        }
        String pom = Files.readString(Path.of("pom.xml"));
        for (var e : api.entrySet()) {
            Class<?> dto = Class.forName(e.getKey());
            if (!hasPomCheck(pom, dto)) {
                missing.add(dto.getSimpleName() + " has no check-compat execution in the dcg profile of pom.xml "
                        + "(candidate ${dcg.generated.dir}/" + dto.getSimpleName() + ".json, base "
                        + "${dcg.baseline.dir}/api-contracts/" + contractId(dto) + "/v<N>.json)");
            }
        }
        if (!missing.isEmpty()) {
            fail("Classes that cross the API without an approved schema or its DCG check (how to add one: "
                    + "api-contracts/README.md; the owner approves it):\n  " + String.join("\n  ", missing));
        }
    }
}
