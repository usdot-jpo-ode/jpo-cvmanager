FROM flyway/flyway:10-alpine

# Create a non-root user to run Flyway migrations
RUN addgroup -S flyway && adduser -S -G flyway flyway \
    && mkdir -p /flyway/sql /flyway/conf \
    && chown -R flyway:flyway /flyway

# Copy only versioned migrations (V prefix).
# The dev sample data (resources/db/sample-data/R__sample_data.sql) is not included.
COPY migration/V*.sql /flyway/sql/
COPY flyway.toml /flyway/conf/flyway.toml

USER flyway
