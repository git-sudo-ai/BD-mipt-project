CREATE VIEW terminal_monitoring.v_terminal_card AS
SELECT
    pt.terminal_id,
    pt.serial_number,
    pt.inventory_number,
    pt.mac_address,
    pt.status,
    pt.installed_dt,
    v.vendor_name,
    tm.model_name,
    tm.terminal_type,
    fv.version_name AS firmware_version,
    ab.bank_name,
    m.merchant_name,
    c.city_name,
    c.timezone
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.firmware_version fv
    ON fv.firmware_id = pt.firmware_id
JOIN terminal_monitoring.terminal_model tm
    ON tm.model_id = fv.model_id
JOIN terminal_monitoring.vendor v
    ON v.vendor_id = tm.vendor_id
JOIN terminal_monitoring.acquire_bank ab
    ON ab.bank_id = pt.bank_id
JOIN terminal_monitoring.merchant m
    ON m.merchant_id = pt.merchant_id
JOIN terminal_monitoring.city c
    ON c.city_id = m.city_id;

CREATE VIEW terminal_monitoring.v_latest_terminal_telemetry AS
WITH ranked_sessions AS (
    SELECT
        ts.terminal_id,
        ts.session_id,
        ts.session_dttm,
        ts.connection_type,
        ts.session_status,
        mr.reading_id,
        mr.cpu_temp_c,
        mr.ram_usage_pct,
        mr.battery_pct,
        mr.uptime_hours,
        mr.signal_dbm,
        mr.paper_roll_status,
        mr.tapmer_status,
        mr.reader_errors_count,
        mr.daily_tx_count,
        mr.daily_tx_amount_rub,
        ROW_NUMBER() OVER (
            PARTITION BY ts.terminal_id
            ORDER BY ts.session_dttm DESC, mr.reading_id DESC
        ) AS rn
    FROM terminal_monitoring.telemetry_session ts
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
)
SELECT
    terminal_id,
    session_id,
    session_dttm,
    connection_type,
    session_status,
    reading_id,
    cpu_temp_c,
    ram_usage_pct,
    battery_pct,
    uptime_hours,
    signal_dbm,
    paper_roll_status,
    tapmer_status,
    reader_errors_count,
    daily_tx_count,
    daily_tx_amount_rub
FROM ranked_sessions
WHERE rn = 1;

CREATE VIEW terminal_monitoring.v_active_terminals AS
SELECT
    terminal_id,
    merchant_id,
    bank_id,
    firmware_id,
    serial_number,
    status
FROM terminal_monitoring.payment_terminal
WHERE status <> 'OFFLINE'
WITH CHECK OPTION;

CREATE VIEW terminal_monitoring.v_problem_terminals AS
SELECT
    pt.terminal_id,
    pt.serial_number,
    pt.status,
    c.city_name,
    m.merchant_name,
    COUNT(ma.alert_id) AS unresolved_alerts_cnt
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.merchant m
    ON m.merchant_id = pt.merchant_id
JOIN terminal_monitoring.city c
    ON c.city_id = m.city_id
LEFT JOIN terminal_monitoring.telemetry_session ts
    ON ts.terminal_id = pt.terminal_id
LEFT JOIN terminal_monitoring.metric_reading mr
    ON mr.session_id = ts.session_id
LEFT JOIN terminal_monitoring.metric_alert ma
    ON ma.reading_id = mr.reading_id
   AND ma.is_resolved = FALSE
GROUP BY pt.terminal_id, pt.serial_number, pt.status, c.city_name, m.merchant_name
HAVING pt.status <> 'ONLINE' OR COUNT(ma.alert_id) > 0;

CREATE MATERIALIZED VIEW terminal_monitoring.mv_city_bank_turnover AS
SELECT
    c.city_name,
    ab.bank_name,
    COUNT(pt.terminal_id) AS total_terminals,
    SUM(CASE WHEN pt.status = 'ONLINE' THEN 1 ELSE 0 END) AS online_terminals,
    SUM(lt.daily_tx_count) AS latest_tx_count,
    SUM(lt.daily_tx_amount_rub)::NUMERIC(14, 2) AS latest_daily_rub
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.merchant m
    ON m.merchant_id = pt.merchant_id
JOIN terminal_monitoring.city c
    ON c.city_id = m.city_id
JOIN terminal_monitoring.acquire_bank ab
    ON ab.bank_id = pt.bank_id
JOIN terminal_monitoring.v_latest_terminal_telemetry lt
    ON lt.terminal_id = pt.terminal_id
GROUP BY c.city_name, ab.bank_name;

CREATE MATERIALIZED VIEW terminal_monitoring.mv_daily_alert_summary AS
SELECT
    DATE_TRUNC('day', ma.alert_dttm)::DATE AS alert_day,
    SUM(CASE WHEN ru.severity = 'INFO' THEN 1 ELSE 0 END) AS info_cnt,
    SUM(CASE WHEN ru.severity = 'WARNING' THEN 1 ELSE 0 END) AS warning_cnt,
    SUM(CASE WHEN ru.severity = 'CRITICAL' THEN 1 ELSE 0 END) AS critical_cnt,
    SUM(CASE WHEN ma.is_resolved = TRUE THEN 1 ELSE 0 END) AS resolved_cnt,
    COUNT(ma.alert_id) AS total_alerts
FROM terminal_monitoring.metric_alert ma
JOIN terminal_monitoring.metric_rule ru
    ON ru.rule_id = ma.rule_id
GROUP BY DATE_TRUNC('day', ma.alert_dttm)::DATE;

SELECT * FROM terminal_monitoring.v_terminal_card LIMIT 5;
SELECT * FROM terminal_monitoring.v_latest_terminal_telemetry LIMIT 5;
SELECT * FROM terminal_monitoring.v_active_terminals LIMIT 5;
SELECT * FROM terminal_monitoring.v_problem_terminals ORDER BY unresolved_alerts_cnt DESC LIMIT 10;

UPDATE terminal_monitoring.v_active_terminals
SET status = 'ONLINE'
WHERE terminal_id = 10;

REFRESH MATERIALIZED VIEW terminal_monitoring.mv_city_bank_turnover;
REFRESH MATERIALIZED VIEW terminal_monitoring.mv_daily_alert_summary;

SELECT * FROM terminal_monitoring.mv_city_bank_turnover ORDER BY latest_daily_rub DESC LIMIT 10;
SELECT * FROM terminal_monitoring.mv_daily_alert_summary ORDER BY alert_day DESC LIMIT 10;
