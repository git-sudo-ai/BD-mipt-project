CREATE OR REPLACE FUNCTION terminal_monitoring.fn_terminal_health_score(
    p_terminal_id INTEGER
)
RETURNS INTEGER
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_score INTEGER := 100;
    v_cpu NUMERIC(5, 2);
    v_bat INTEGER;
    v_paper VARCHAR(10);
    v_tamper VARCHAR(20);
    v_errors INTEGER;
    v_open_alerts INTEGER;
BEGIN
    SELECT
        mr.cpu_temp_c,
        mr.battery_pct,
        mr.paper_roll_status,
        mr.tapmer_status,
        mr.reader_errors_count
    INTO v_cpu, v_bat, v_paper, v_tamper, v_errors
    FROM terminal_monitoring.telemetry_session ts
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
    WHERE ts.terminal_id = p_terminal_id
    ORDER BY ts.session_dttm DESC, mr.reading_id DESC
    LIMIT 1;

    IF v_cpu IS NULL THEN
        RAISE EXCEPTION 'Замеры телеметрии для терминала % не найдены', p_terminal_id;
    END IF;

    IF v_tamper = 'TAMPERED' THEN
        RETURN 0;
    END IF;

    IF v_cpu > 65 THEN
        v_score := v_score - 25;
    ELSIF v_cpu > 58 THEN
        v_score := v_score - 10;
    END IF;

    IF v_bat IS NOT NULL AND v_bat <= 15 THEN
        v_score := v_score - 20;
    ELSIF v_bat IS NOT NULL AND v_bat <= 25 THEN
        v_score := v_score - 10;
    END IF;

    IF v_paper = 'EMPTY' THEN
        v_score := v_score - 15;
    ELSIF v_paper = 'LOW' THEN
        v_score := v_score - 5;
    END IF;

    IF v_errors >= 5 THEN
        v_score := v_score - 15;
    ELSIF v_errors >= 2 THEN
        v_score := v_score - 5;
    END IF;

    SELECT COUNT(*)
    INTO v_open_alerts
    FROM terminal_monitoring.telemetry_session ts
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
    JOIN terminal_monitoring.metric_alert ma
        ON ma.reading_id = mr.reading_id
    WHERE ts.terminal_id = p_terminal_id
      AND ma.is_resolved = FALSE;

    v_score := v_score - v_open_alerts * 5;
    IF v_score < 0 THEN
        v_score := 0;
    END IF;

    RETURN v_score;
END;
$$;

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_get_terminals_requiring_update(
    p_city_name VARCHAR DEFAULT NULL
)
RETURNS TABLE (
    terminal_id INTEGER,
    serial_number VARCHAR,
    city_name VARCHAR,
    model_name VARCHAR,
    current_firmware VARCHAR,
    recommended_firmware VARCHAR,
    ready_for_ota BOOLEAN
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        pt.terminal_id,
        pt.serial_number,
        c.city_name,
        tm.model_name,
        fv.version_name AS current_firmware,
        (
            SELECT newer.version_name
            FROM terminal_monitoring.firmware_version newer
            WHERE newer.model_id = tm.model_id
              AND newer.release_date > fv.release_date
            ORDER BY newer.release_date DESC
            LIMIT 1
        ) AS recommended_firmware,
        CASE
            WHEN tm.has_battery = FALSE THEN TRUE
            WHEN (
                SELECT mr.battery_pct
                FROM terminal_monitoring.telemetry_session ts
                JOIN terminal_monitoring.metric_reading mr
                    ON mr.session_id = ts.session_id
                WHERE ts.terminal_id = pt.terminal_id
                ORDER BY ts.session_dttm DESC, mr.reading_id DESC
                LIMIT 1
            ) >= (
                SELECT newer.min_battery_req_pct
                FROM terminal_monitoring.firmware_version newer
                WHERE newer.model_id = tm.model_id
                  AND newer.release_date > fv.release_date
                ORDER BY newer.release_date DESC
                LIMIT 1
            ) THEN TRUE
            ELSE FALSE
        END AS ready_for_ota
    FROM terminal_monitoring.payment_terminal pt
    JOIN terminal_monitoring.firmware_version fv
        ON fv.firmware_id = pt.firmware_id
    JOIN terminal_monitoring.terminal_model tm
        ON tm.model_id = fv.model_id
    JOIN terminal_monitoring.merchant m
        ON m.merchant_id = pt.merchant_id
    JOIN terminal_monitoring.city c
        ON c.city_id = m.city_id
    WHERE EXISTS (
        SELECT 1
        FROM terminal_monitoring.firmware_version crit_fw
        WHERE crit_fw.model_id = tm.model_id
          AND crit_fw.release_date > fv.release_date
          AND crit_fw.is_critical = TRUE
    )
      AND (p_city_name IS NULL OR c.city_name = p_city_name);
$$;

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_evaluate_reading_alerts(
    p_reading_id INTEGER
)
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_cpu NUMERIC(5, 2);
    v_bat INTEGER;
    v_err INTEGER;
    v_session_dt TIMESTAMP;
    v_rule_id INTEGER;
    v_created INTEGER := 0;
BEGIN
    SELECT mr.cpu_temp_c, mr.battery_pct, mr.reader_errors_count, ts.session_dttm
    INTO v_cpu, v_bat, v_err, v_session_dt
    FROM terminal_monitoring.metric_reading mr
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.session_id = mr.session_id
    WHERE mr.reading_id = p_reading_id;

    IF v_session_dt IS NULL THEN
        RAISE EXCEPTION 'Замер с reading_id = % не найден', p_reading_id;
    END IF;

    IF v_cpu > 65 THEN
        SELECT rule_id INTO v_rule_id
        FROM terminal_monitoring.metric_rule
        WHERE rule_code = 'CPU_CRIT_65';

        IF v_rule_id IS NOT NULL AND NOT EXISTS (
            SELECT 1
            FROM terminal_monitoring.metric_alert
            WHERE reading_id = p_reading_id AND rule_id = v_rule_id
        ) THEN
            INSERT INTO terminal_monitoring.metric_alert (reading_id, rule_id, alert_dttm, triggered_value, is_resolved)
            VALUES (p_reading_id, v_rule_id, v_session_dt, v_cpu, FALSE);
            v_created := v_created + 1;
        END IF;
    END IF;

    IF v_bat IS NOT NULL AND v_bat <= 15 THEN
        SELECT rule_id INTO v_rule_id
        FROM terminal_monitoring.metric_rule
        WHERE rule_code = 'BAT_CRIT_15';

        IF v_rule_id IS NOT NULL AND NOT EXISTS (
            SELECT 1
            FROM terminal_monitoring.metric_alert
            WHERE reading_id = p_reading_id AND rule_id = v_rule_id
        ) THEN
            INSERT INTO terminal_monitoring.metric_alert (reading_id, rule_id, alert_dttm, triggered_value, is_resolved)
            VALUES (p_reading_id, v_rule_id, v_session_dt, v_bat, FALSE);
            v_created := v_created + 1;
        END IF;
    END IF;

    IF v_err >= 10 THEN
        SELECT rule_id INTO v_rule_id
        FROM terminal_monitoring.metric_rule
        WHERE rule_code = 'ERR_CRIT_10';

        IF v_rule_id IS NOT NULL AND NOT EXISTS (
            SELECT 1
            FROM terminal_monitoring.metric_alert
            WHERE reading_id = p_reading_id AND rule_id = v_rule_id
        ) THEN
            INSERT INTO terminal_monitoring.metric_alert (reading_id, rule_id, alert_dttm, triggered_value, is_resolved)
            VALUES (p_reading_id, v_rule_id, v_session_dt, v_err, FALSE);
            v_created := v_created + 1;
        END IF;
    END IF;

    RETURN v_created;
END;
$$;

CREATE OR REPLACE PROCEDURE terminal_monitoring.sp_close_terminal_alerts(
    p_terminal_id INTEGER,
    p_note TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_cnt INTEGER;
BEGIN
    IF p_note IS NULL OR TRIM(p_note) = '' THEN
        RAISE EXCEPTION 'Необходимо указать комментарий закрытия инцидентов';
    END IF;

    SELECT COUNT(*)
    INTO v_cnt
    FROM terminal_monitoring.metric_alert ma
    JOIN terminal_monitoring.metric_reading mr
        ON mr.reading_id = ma.reading_id
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.session_id = mr.session_id
    WHERE ts.terminal_id = p_terminal_id
      AND ma.is_resolved = FALSE;

    UPDATE terminal_monitoring.metric_alert
    SET is_resolved = TRUE,
        resolved_dttm = CURRENT_TIMESTAMP,
        resolved_notes = p_note
    WHERE is_resolved = FALSE
      AND reading_id IN (
          SELECT mr.reading_id
          FROM terminal_monitoring.metric_reading mr
          JOIN terminal_monitoring.telemetry_session ts
              ON ts.session_id = mr.session_id
          WHERE ts.terminal_id = p_terminal_id
      );

    RAISE NOTICE 'Для терминала % закрыто инцидентов: %', p_terminal_id, v_cnt;
END;
$$;

CREATE OR REPLACE PROCEDURE terminal_monitoring.sp_register_telemetry_check(
    p_terminal_id INTEGER,
    p_operator_id INTEGER,
    p_connection_type VARCHAR,
    p_cpu_temp NUMERIC,
    p_battery_pct INTEGER,
    p_paper_status VARCHAR
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_session_id INTEGER;
    v_reading_id INTEGER;
    v_alerts_cnt INTEGER;
BEGIN
    INSERT INTO terminal_monitoring.telemetry_session (
        terminal_id, operator_id, session_dttm, connection_type,
        ip_address, duration_sec, bytes_transferred, session_status
    )
    VALUES (
        p_terminal_id, p_operator_id, CURRENT_TIMESTAMP, p_connection_type,
        '10.147.32.238', 40, 15000, 'SUCCESS'
    )
    RETURNING session_id INTO v_session_id;

    INSERT INTO terminal_monitoring.metric_reading (
        session_id, cpu_temp_c, ram_usage_pct, battery_pct, uptime_hours,
        signal_dbm, paper_roll_status, tapmer_status, reader_errors_count,
        daily_tx_count, daily_tx_amount_rub
    )
    VALUES (
        v_session_id, p_cpu_temp, 65, p_battery_pct, 100,
        -75, p_paper_status, 'SECURE', 0,
        120, 85000.00
    )
    RETURNING reading_id INTO v_reading_id;

    SELECT terminal_monitoring.fn_evaluate_reading_alerts(v_reading_id)
    INTO v_alerts_cnt;

    IF v_alerts_cnt > 0 OR p_paper_status = 'EMPTY' THEN
        UPDATE terminal_monitoring.payment_terminal
        SET status = 'WARNING'
        WHERE terminal_id = p_terminal_id;
    ELSE
        UPDATE terminal_monitoring.payment_terminal
        SET status = 'ONLINE'
        WHERE terminal_id = p_terminal_id;
    END IF;

    RAISE NOTICE 'Зарегистрирован сеанс %, замер %, создано алертов: %',
        v_session_id, v_reading_id, v_alerts_cnt;
END;
$$;

SELECT terminal_id, serial_number, terminal_monitoring.fn_terminal_health_score(terminal_id) AS health_score
FROM terminal_monitoring.payment_terminal
WHERE terminal_id IN (1, 4, 41, 56);

SELECT * FROM terminal_monitoring.fn_get_terminals_requiring_update('Севастополь') LIMIT 10;

INSERT INTO terminal_monitoring.telemetry_session (
    terminal_id, operator_id, session_dttm, connection_type,
    ip_address, duration_sec, bytes_transferred, session_status
)
VALUES (3, 1, CURRENT_TIMESTAMP, '4G_LTE', '10.173.177.144', 32, 14000, 'SUCCESS');

INSERT INTO terminal_monitoring.metric_reading (
    session_id, cpu_temp_c, ram_usage_pct, battery_pct, uptime_hours,
    signal_dbm, paper_roll_status, tapmer_status, reader_errors_count,
    daily_tx_count, daily_tx_amount_rub
)
VALUES (
    (SELECT MAX(session_id) FROM terminal_monitoring.telemetry_session WHERE terminal_id = 3),
    67.50, 74, 10, 95, -80, 'OK', 'SECURE', 0, 90, 51000.00
);

SELECT terminal_monitoring.fn_evaluate_reading_alerts(
    (SELECT MAX(reading_id) FROM terminal_monitoring.metric_reading)
) AS created_alerts;

CALL terminal_monitoring.sp_close_terminal_alerts(4, 'Плановое закрытие после проверки на точке');

CALL terminal_monitoring.sp_register_telemetry_check(
    2, 1, '4G_LTE', 66.40, 12, 'OK'
);
