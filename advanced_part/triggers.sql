CREATE OR REPLACE FUNCTION terminal_monitoring.fn_trg_session_validate_operator()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.connection_type IN ('4G_LTE', 'GPRS') AND NEW.operator_id IS NULL THEN
        RAISE EXCEPTION 'Для мобильного подключения (%) должен быть указан operator_id', NEW.connection_type;
    END IF;

    IF NEW.connection_type IN ('Wi-Fi', 'Ethernet') THEN
        NEW.operator_id := NULL;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_session_validate_operator
BEFORE INSERT OR UPDATE
ON terminal_monitoring.telemetry_session
FOR EACH ROW
EXECUTE FUNCTION terminal_monitoring.fn_trg_session_validate_operator();

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_trg_terminal_validate_firmware()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_old_model_id INTEGER;
    v_new_model_id INTEGER;
    v_min_bat INTEGER;
    v_has_bat BOOLEAN;
    v_last_bat INTEGER;
BEGIN
    IF NEW.firmware_id <> OLD.firmware_id THEN
        SELECT model_id INTO v_old_model_id
        FROM terminal_monitoring.firmware_version
        WHERE firmware_id = OLD.firmware_id;

        SELECT fv.model_id, fv.min_battery_req_pct, tm.has_battery
        INTO v_new_model_id, v_min_bat, v_has_bat
        FROM terminal_monitoring.firmware_version fv
        JOIN terminal_monitoring.terminal_model tm
            ON tm.model_id = fv.model_id
        WHERE fv.firmware_id = NEW.firmware_id;

        IF v_new_model_id <> v_old_model_id THEN
            RAISE EXCEPTION 'Нельзя установить прошивку модели % на терминал модели %',
                v_new_model_id, v_old_model_id;
        END IF;

        IF v_has_bat = TRUE AND v_min_bat > 0 THEN
            SELECT mr.battery_pct INTO v_last_bat
            FROM terminal_monitoring.telemetry_session ts
            JOIN terminal_monitoring.metric_reading mr
                ON mr.session_id = ts.session_id
            WHERE ts.terminal_id = NEW.terminal_id
            ORDER BY ts.session_dttm DESC, mr.reading_id DESC
            LIMIT 1;

            IF v_last_bat IS NOT NULL AND v_last_bat < v_min_bat THEN
                RAISE EXCEPTION 'Недостаточный заряд АКБ (%) для установки прошивки (требуется >= %)',
                    v_last_bat, v_min_bat;
            END IF;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_terminal_validate_firmware
BEFORE UPDATE
ON terminal_monitoring.payment_terminal
FOR EACH ROW
EXECUTE FUNCTION terminal_monitoring.fn_trg_terminal_validate_firmware();

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_trg_reading_auto_monitor()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_terminal_id INTEGER;
    v_session_dttm TIMESTAMP;
    v_rule_id INTEGER;
BEGIN
    SELECT terminal_id, session_dttm
    INTO v_terminal_id, v_session_dttm
    FROM terminal_monitoring.telemetry_session
    WHERE session_id = NEW.session_id;

    IF NEW.tapmer_status = 'TAMPERED' THEN
        UPDATE terminal_monitoring.payment_terminal
        SET status = 'ERROR'
        WHERE terminal_id = v_terminal_id;
    ELSIF NEW.cpu_temp_c > 65 OR NEW.paper_roll_status = 'EMPTY' THEN
        UPDATE terminal_monitoring.payment_terminal
        SET status = 'WARNING'
        WHERE terminal_id = v_terminal_id
          AND status = 'ONLINE';
    END IF;

    IF NEW.cpu_temp_c > 65 THEN
        SELECT rule_id INTO v_rule_id
        FROM terminal_monitoring.metric_rule
        WHERE rule_code = 'CPU_CRIT_65';

        IF v_rule_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM terminal_monitoring.metric_alert
            WHERE reading_id = NEW.reading_id AND rule_id = v_rule_id
        ) THEN
            INSERT INTO terminal_monitoring.metric_alert (
                reading_id, rule_id, alert_dttm, triggered_value, is_resolved
            )
            VALUES (
                NEW.reading_id, v_rule_id, v_session_dttm, NEW.cpu_temp_c, FALSE
            );
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_reading_auto_monitor
AFTER INSERT
ON terminal_monitoring.metric_reading
FOR EACH ROW
EXECUTE FUNCTION terminal_monitoring.fn_trg_reading_auto_monitor();

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_trg_alert_check_resolution()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.is_resolved = TRUE AND OLD.is_resolved = FALSE THEN
        IF NEW.resolved_notes IS NULL OR TRIM(NEW.resolved_notes) = '' THEN
            RAISE EXCEPTION 'При закрытии алерта необходимо заполнить resolved_notes';
        END IF;

        IF NEW.resolved_dttm IS NULL THEN
            NEW.resolved_dttm := CURRENT_TIMESTAMP;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_alert_check_resolution
BEFORE UPDATE
ON terminal_monitoring.metric_alert
FOR EACH ROW
EXECUTE FUNCTION terminal_monitoring.fn_trg_alert_check_resolution();

INSERT INTO terminal_monitoring.telemetry_session (
    terminal_id, operator_id, session_dttm, connection_type, ip_address, duration_sec, bytes_transferred, session_status
)
VALUES (1, 1, CURRENT_TIMESTAMP, 'Wi-Fi', '10.118.9.9', 35, 12000, 'SUCCESS');

SELECT session_id, terminal_id, operator_id, connection_type
FROM terminal_monitoring.telemetry_session
WHERE terminal_id = 1
ORDER BY session_id DESC
LIMIT 1;

UPDATE terminal_monitoring.payment_terminal
SET firmware_id = 20
WHERE terminal_id = 5;

INSERT INTO terminal_monitoring.metric_reading (
    session_id, cpu_temp_c, ram_usage_pct, battery_pct, uptime_hours,
    signal_dbm, paper_roll_status, tapmer_status, reader_errors_count,
    daily_tx_count, daily_tx_amount_rub
)
VALUES (
    (SELECT MAX(session_id) FROM terminal_monitoring.telemetry_session WHERE terminal_id = 1),
    68.50, 72, 95, 100, -60, 'OK', 'SECURE', 0, 80, 45200.00
);

SELECT ma.alert_id, ru.rule_code, ma.triggered_value, pt.status
FROM terminal_monitoring.metric_alert ma
JOIN terminal_monitoring.metric_rule ru
    ON ru.rule_id = ma.rule_id
JOIN terminal_monitoring.metric_reading mr
    ON mr.reading_id = ma.reading_id
JOIN terminal_monitoring.telemetry_session ts
    ON ts.session_id = mr.session_id
JOIN terminal_monitoring.payment_terminal pt
    ON pt.terminal_id = ts.terminal_id
WHERE ts.terminal_id = 1
ORDER BY ma.alert_id DESC
LIMIT 1;

UPDATE terminal_monitoring.metric_alert
SET is_resolved = TRUE,
    resolved_notes = 'Сигнал восстановился, проверка проведена'
WHERE alert_id = 11;

SELECT alert_id, is_resolved, resolved_dttm, resolved_notes
FROM terminal_monitoring.metric_alert
WHERE alert_id = 11;
