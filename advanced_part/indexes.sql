CREATE INDEX idx_payment_terminal_status
    ON terminal_monitoring.payment_terminal (status)
    WHERE status <> 'ONLINE';

CREATE INDEX idx_telemetry_session_terminal_dttm
    ON terminal_monitoring.telemetry_session (terminal_id, session_dttm);

CREATE INDEX idx_telemetry_session_ip
    ON terminal_monitoring.telemetry_session USING hash (ip_address);

CREATE INDEX idx_metric_reading_session_id
    ON terminal_monitoring.metric_reading (session_id);

CREATE INDEX idx_metric_alert_unresolved_dttm
    ON terminal_monitoring.metric_alert (alert_dttm)
    WHERE is_resolved = FALSE;

CREATE INDEX idx_metric_alert_reading_id
    ON terminal_monitoring.metric_alert (reading_id);

ANALYZE;

EXPLAIN ANALYZE
SELECT session_id, session_dttm, session_status
FROM terminal_monitoring.telemetry_session
WHERE terminal_id = 5
ORDER BY session_dttm DESC;

EXPLAIN ANALYZE
SELECT session_id, terminal_id, session_dttm
FROM terminal_monitoring.telemetry_session
WHERE ip_address = '10.147.32.238';

EXPLAIN ANALYZE
SELECT reading_id, cpu_temp_c
FROM terminal_monitoring.metric_reading
WHERE session_id = 120;

EXPLAIN ANALYZE
SELECT alert_id, reading_id, rule_id, alert_dttm
FROM terminal_monitoring.metric_alert
WHERE is_resolved = FALSE
  AND alert_dttm >= TIMESTAMP '2026-10-25 00:00:00';
