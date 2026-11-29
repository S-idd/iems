// Development-only generator; run with target/classes and Maven's resolved classpath.
import org.hibernate.boot.MetadataSources;
import org.hibernate.boot.registry.StandardServiceRegistryBuilder;
import java.nio.file.*;

class ExportSchema {
    public static void main(String[] args) throws Exception {
        var registry = new StandardServiceRegistryBuilder()
                .applySetting("hibernate.dialect", args[0])
                .applySetting("hibernate.physical_naming_strategy", "org.hibernate.boot.model.naming.CamelCaseToUnderscoresNamingStrategy")
                .applySetting("hibernate.temp.use_jdbc_metadata_defaults", "false")
                .applySetting("jakarta.persistence.schema-generation.database.action", "none")
                .applySetting("jakarta.persistence.schema-generation.scripts.action", "create")
                .applySetting("jakarta.persistence.schema-generation.scripts.create-target", args[1])
                .applySetting("hibernate.hbm2ddl.delimiter", ";")
                .build();
        try {
            var sources = new MetadataSources(registry);
            try (var files = Files.list(Path.of("src/main/java/com/iems/model/entity"))) {
                for (var file : files.filter(p -> p.toString().endsWith(".java")).toList()) {
                    sources.addAnnotatedClass(Class.forName("com.iems.model.entity." + file.getFileName().toString().replace(".java", "")));
                }
            }
            sources.buildMetadata().buildSessionFactory().close();
        } finally { StandardServiceRegistryBuilder.destroy(registry); }
    }
}
