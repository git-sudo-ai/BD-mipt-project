-- 1. Статистика терминалов и суммарный оборот по городам и банкам
SELECT
    c.city_name,
    ab.bank_name,
    COUNT(pt.terminal_id) AS total_terminals,
    SUM(CASE WHEN pt.status = 'ONLINE' THEN 1 ELSE 0 END) AS online_cnt,
    SUM(CASE WHEN pt.status IN ('WARNING', 'ERROR', 'OFFLINE') THEN 1 ELSE 0 END) AS problem_cnt,
    (100.0 * SUM(CASE WHEN pt.status IN ('WARNING', 'ERROR', 'OFFLINE') THEN 1 ELSE 0 END)
        / COUNT(pt.terminal_id))::NUMERIC(5, 2) AS problem_pct,
    SUM(latest_mr.daily_tx_amount_rub)::NUMERIC(14, 2) AS total_latest_daily_rub
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.merchant m
    ON m.merchant_id = pt.merchant_id
JOIN terminal_monitoring.city c
    ON c.city_id = m.city_id
JOIN terminal_monitoring.acquire_bank ab
    ON ab.bank_id = pt.bank_id
JOIN (
    SELECT
        ts.terminal_id,
        mr.daily_tx_amount_rub
    FROM terminal_monitoring.telemetry_session ts
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
    WHERE mr.reading_id = (
        SELECT MAX(mr2.reading_id)
        FROM terminal_monitoring.telemetry_session ts2
        JOIN terminal_monitoring.metric_reading mr2
            ON mr2.session_id = ts2.session_id
        WHERE ts2.terminal_id = ts.terminal_id
    )
) latest_mr
    ON latest_mr.terminal_id = pt.terminal_id
GROUP BY c.city_name, ab.bank_name
HAVING COUNT(pt.terminal_id) >= 2
ORDER BY problem_pct DESC, total_latest_daily_rub DESC;

-- 2. Надежность каналов связи и операторов 
SELECT
    ts.connection_type,
    CASE
        WHEN no.operator_name IS NULL THEN 'Без оператора (Wi-Fi / Ethernet)'
        ELSE no.operator_name
    END AS operator_label,
    COUNT(ts.session_id) AS session_cnt,
    SUM(CASE WHEN ts.session_status IN ('TIMEOUT', 'DROPPED') THEN 1 ELSE 0 END) AS failed_sessions,
    (100.0 * SUM(CASE WHEN ts.session_status IN ('TIMEOUT', 'DROPPED') THEN 1 ELSE 0 END)
        / COUNT(ts.session_id))::NUMERIC(5, 2) AS fail_rate_pct,
    AVG(ts.duration_sec)::NUMERIC(10, 1) AS avg_duration_sec,
    AVG(mr.signal_dbm)::NUMERIC(10, 1) AS avg_signal_dbm
FROM terminal_monitoring.telemetry_session ts
LEFT JOIN terminal_monitoring.network_operator no
    ON no.operator_id = ts.operator_id
JOIN terminal_monitoring.metric_reading mr
    ON mr.session_id = ts.session_id
GROUP BY ts.connection_type, no.operator_name
ORDER BY ts.connection_type, session_cnt DESC;

-- 3. Терминалы с критическими показателями в последнем сеансе
WITH ranked_readings AS (
    SELECT
        pt.terminal_id,
        pt.serial_number,
        c.city_name,
        m.merchant_name,
        tm.model_name,
        fv.min_battery_req_pct,
        ts.session_dttm,
        mr.cpu_temp_c,
        mr.battery_pct,
        mr.paper_roll_status,
        mr.tapmer_status,
        ROW_NUMBER() OVER (
            PARTITION BY pt.terminal_id
            ORDER BY ts.session_dttm DESC, mr.reading_id DESC
        ) AS rn
    FROM terminal_monitoring.payment_terminal pt
    JOIN terminal_monitoring.merchant m
        ON m.merchant_id = pt.merchant_id
    JOIN terminal_monitoring.city c
        ON c.city_id = m.city_id
    JOIN terminal_monitoring.firmware_version fv
        ON fv.firmware_id = pt.firmware_id
    JOIN terminal_monitoring.terminal_model tm
        ON tm.model_id = fv.model_id
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.terminal_id = pt.terminal_id
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
)
SELECT
    terminal_id,
    serial_number,
    model_name,
    city_name || ', ' || merchant_name AS location_info,
    session_dttm,
    cpu_temp_c,
    battery_pct,
    min_battery_req_pct,
    paper_roll_status,
    tapmer_status
FROM ranked_readings
WHERE rn = 1
  AND (
      paper_roll_status = 'EMPTY'
      OR cpu_temp_c > 60
      OR (battery_pct IS NOT NULL AND battery_pct < min_battery_req_pct)
      OR tapmer_status = 'TAMPERED'
  )
ORDER BY cpu_temp_c DESC, battery_pct ASC;

-- 4. Скачки температуры процессора и изменение заряда между соседними сеансами
WITH session_dynamics AS (
    SELECT
        pt.terminal_id,
        pt.serial_number,
        ts.session_dttm,
        mr.cpu_temp_c,
        mr.battery_pct,
        LAG(ts.session_dttm) OVER (
            PARTITION BY pt.terminal_id
            ORDER BY ts.session_dttm, mr.reading_id
        ) AS prev_session_dttm,
        LAG(mr.cpu_temp_c) OVER (
            PARTITION BY pt.terminal_id
            ORDER BY ts.session_dttm, mr.reading_id
        ) AS prev_cpu_temp_c,
        LAG(mr.battery_pct) OVER (
            PARTITION BY pt.terminal_id
            ORDER BY ts.session_dttm, mr.reading_id
        ) AS prev_battery_pct
    FROM terminal_monitoring.payment_terminal pt
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.terminal_id = pt.terminal_id
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
)
SELECT
    terminal_id,
    serial_number,
    prev_session_dttm,
    session_dttm,
    (session_dttm - prev_session_dttm) AS interval_between_sessions,
    prev_cpu_temp_c,
    cpu_temp_c,
    (cpu_temp_c - prev_cpu_temp_c)::NUMERIC(6, 2) AS delta_temp_c,
    prev_battery_pct,
    battery_pct,
    (battery_pct - prev_battery_pct) AS delta_battery_pct
FROM session_dynamics
WHERE prev_cpu_temp_c IS NOT NULL
  AND (cpu_temp_c - prev_cpu_temp_c) >= 4.0
ORDER BY delta_temp_c DESC, session_dttm DESC;

-- 5. Первый, последний и экстремальные замеры температуры и оборота по каждому терминалу
WITH terminal_profile AS (
    SELECT DISTINCT
        pt.terminal_id,
        pt.serial_number,
        tm.model_name,
        FIRST_VALUE(mr.cpu_temp_c) OVER term_win AS first_temp_c,
        LAST_VALUE(mr.cpu_temp_c) OVER term_win AS last_temp_c,
        MIN(mr.cpu_temp_c) OVER term_win AS min_temp_c,
        MAX(mr.cpu_temp_c) OVER term_win AS max_temp_c,
        FIRST_VALUE(mr.daily_tx_amount_rub) OVER term_win AS first_daily_rub,
        LAST_VALUE(mr.daily_tx_amount_rub) OVER term_win AS last_daily_rub,
        COUNT(mr.reading_id) OVER (PARTITION BY pt.terminal_id) AS readings_cnt
    FROM terminal_monitoring.payment_terminal pt
    JOIN terminal_monitoring.firmware_version fv
        ON fv.firmware_id = pt.firmware_id
    JOIN terminal_monitoring.terminal_model tm
        ON tm.model_id = fv.model_id
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.terminal_id = pt.terminal_id
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
    WINDOW term_win AS (
        PARTITION BY pt.terminal_id
        ORDER BY ts.session_dttm, mr.reading_id
        ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
    )
)
SELECT
    terminal_id,
    serial_number,
    model_name,
    readings_cnt,
    first_temp_c,
    last_temp_c,
    min_temp_c,
    max_temp_c,
    (last_daily_rub - first_daily_rub)::NUMERIC(14, 2) AS turnover_diff_rub
FROM terminal_profile
WHERE readings_cnt >= 3
ORDER BY (max_temp_c - min_temp_c) DESC, readings_cnt DESC
LIMIT 25;

-- 6. Топ2 торговые точки в каждом городе по среднему обороту и доля в обороте города
WITH merchant_stats AS (
    SELECT
        c.city_name,
        m.merchant_id,
        m.merchant_name,
        m.mcc_code,
        COUNT(ts.session_id) AS session_cnt,
        AVG(mr.daily_tx_amount_rub)::NUMERIC(14, 2) AS avg_session_tx_rub,
        SUM(mr.daily_tx_amount_rub)::NUMERIC(14, 2) AS total_merchant_tx_rub
    FROM terminal_monitoring.city c
    JOIN terminal_monitoring.merchant m
        ON m.city_id = c.city_id
    JOIN terminal_monitoring.payment_terminal pt
        ON pt.merchant_id = m.merchant_id
    JOIN terminal_monitoring.telemetry_session ts
        ON ts.terminal_id = pt.terminal_id
    JOIN terminal_monitoring.metric_reading mr
        ON mr.session_id = ts.session_id
    GROUP BY c.city_name, m.merchant_id, m.merchant_name, m.mcc_code
),
ranked_merchants AS (
    SELECT
        city_name,
        merchant_id,
        merchant_name,
        mcc_code,
        session_cnt,
        avg_session_tx_rub,
        total_merchant_tx_rub,
        DENSE_RANK() OVER (
            PARTITION BY city_name
            ORDER BY avg_session_tx_rub DESC
        ) AS city_rank,
        CASE
            WHEN SUM(total_merchant_tx_rub) OVER (PARTITION BY city_name) > 0 THEN
                (100.0 * total_merchant_tx_rub
                    / SUM(total_merchant_tx_rub) OVER (PARTITION BY city_name))::NUMERIC(5, 2)
            ELSE 0
        END AS city_share_pct
    FROM merchant_stats
)
SELECT
    city_name,
    city_rank,
    merchant_name,
    mcc_code,
    session_cnt,
    avg_session_tx_rub,
    total_merchant_tx_rub,
    city_share_pct
FROM ranked_merchants
WHERE city_rank <= 2
ORDER BY city_name, city_rank, total_merchant_tx_rub DESC;

-- 7. Терминалы на старой прошивке при наличии более нового важного релиза
SELECT
    pt.terminal_id,
    pt.serial_number,
    pt.status,
    CASE
        WHEN POSITION(v.vendor_name IN tm.model_name) > 0 THEN tm.model_name
        ELSE v.vendor_name || ' ' || tm.model_name
    END AS device_model,
    fv.version_name AS installed_firmware,
    fv.release_date AS installed_fw_date,
    c.city_name,
    (
        SELECT COUNT(*)
        FROM terminal_monitoring.telemetry_session ts
        JOIN terminal_monitoring.metric_reading mr
            ON mr.session_id = ts.session_id
        JOIN terminal_monitoring.metric_alert ma
            ON ma.reading_id = mr.reading_id
        WHERE ts.terminal_id = pt.terminal_id
          AND ma.is_resolved = FALSE
    ) AS unresolved_alerts_cnt
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.firmware_version fv
    ON fv.firmware_id = pt.firmware_id
JOIN terminal_monitoring.terminal_model tm
    ON tm.model_id = fv.model_id
JOIN terminal_monitoring.vendor v
    ON v.vendor_id = tm.vendor_id
JOIN terminal_monitoring.merchant m
    ON m.merchant_id = pt.merchant_id
JOIN terminal_monitoring.city c
    ON c.city_id = m.city_id
WHERE EXISTS (
    SELECT 1
    FROM terminal_monitoring.firmware_version newer_fv
    WHERE newer_fv.model_id = tm.model_id
      AND newer_fv.release_date > fv.release_date
      AND newer_fv.is_critical = TRUE
)
ORDER BY unresolved_alerts_cnt DESC, fv.release_date ASC, pt.terminal_id;

-- 8. Терминалы со средним числом ошибок ридера вдвое выше среднего по производителю
SELECT
    pt.terminal_id,
    pt.serial_number,
    v.vendor_name,
    tm.model_name,
    AVG(mr.reader_errors_count)::NUMERIC(10, 2) AS terminal_avg_errors,
    (
        SELECT AVG(mr2.reader_errors_count)::NUMERIC(10, 2)
        FROM terminal_monitoring.payment_terminal pt2
        JOIN terminal_monitoring.firmware_version fv2
            ON fv2.firmware_id = pt2.firmware_id
        JOIN terminal_monitoring.terminal_model tm2
            ON tm2.model_id = fv2.model_id
        JOIN terminal_monitoring.telemetry_session ts2
            ON ts2.terminal_id = pt2.terminal_id
        JOIN terminal_monitoring.metric_reading mr2
            ON mr2.session_id = ts2.session_id
        WHERE tm2.vendor_id = v.vendor_id
    ) AS vendor_avg_errors
FROM terminal_monitoring.payment_terminal pt
JOIN terminal_monitoring.firmware_version fv
    ON fv.firmware_id = pt.firmware_id
JOIN terminal_monitoring.terminal_model tm
    ON tm.model_id = fv.model_id
JOIN terminal_monitoring.vendor v
    ON v.vendor_id = tm.vendor_id
JOIN terminal_monitoring.telemetry_session ts
    ON ts.terminal_id = pt.terminal_id
JOIN terminal_monitoring.metric_reading mr
    ON mr.session_id = ts.session_id
GROUP BY pt.terminal_id, pt.serial_number, v.vendor_id, v.vendor_name, tm.model_name
HAVING AVG(mr.reader_errors_count) >= 2 * (
    SELECT AVG(mr3.reader_errors_count)
    FROM terminal_monitoring.payment_terminal pt3
    JOIN terminal_monitoring.firmware_version fv3
        ON fv3.firmware_id = pt3.firmware_id
    JOIN terminal_monitoring.terminal_model tm3
        ON tm3.model_id = fv3.model_id
    JOIN terminal_monitoring.telemetry_session ts3
        ON ts3.terminal_id = pt3.terminal_id
    JOIN terminal_monitoring.metric_reading mr3
        ON mr3.session_id = ts3.session_id
    WHERE tm3.vendor_id = v.vendor_id
)
  AND AVG(mr.reader_errors_count) > 0
ORDER BY terminal_avg_errors DESC;

-- 9. Частота срабатываний правил мониторинга и среднее время закрытия инцидентов
SELECT
    ru.rule_code,
    ru.metric_name,
    ru.severity,
    COUNT(ma.alert_id) AS triggered_cnt,
    SUM(CASE WHEN ma.is_resolved = TRUE THEN 1 ELSE 0 END) AS resolved_cnt,
    AVG(
        CASE
            WHEN ma.is_resolved = TRUE AND ma.resolved_dttm IS NOT NULL
            THEN ma.resolved_dttm - ma.alert_dttm
            ELSE NULL
        END
    ) AS avg_resolution_time,
    DENSE_RANK() OVER (ORDER BY COUNT(ma.alert_id) DESC) AS frequency_rank
FROM terminal_monitoring.metric_rule ru
LEFT JOIN terminal_monitoring.metric_alert ma
    ON ma.rule_id = ru.rule_id
GROUP BY ru.rule_id, ru.rule_code, ru.metric_name, ru.severity
ORDER BY frequency_rank, ru.rule_code;

-- 10. Динамика инцидентов по дням и скользящее среднее за 3 дня
WITH daily_alerts AS (
    SELECT
        DATE_TRUNC('day', ma.alert_dttm)::DATE AS alert_day,
        SUM(CASE WHEN ru.severity = 'INFO' THEN 1 ELSE 0 END) AS info_cnt,
        SUM(CASE WHEN ru.severity = 'WARNING' THEN 1 ELSE 0 END) AS warning_cnt,
        SUM(CASE WHEN ru.severity = 'CRITICAL' THEN 1 ELSE 0 END) AS critical_cnt,
        COUNT(ma.alert_id) AS total_alerts
    FROM terminal_monitoring.metric_alert ma
    JOIN terminal_monitoring.metric_rule ru
        ON ru.rule_id = ma.rule_id
    GROUP BY DATE_TRUNC('day', ma.alert_dttm)::DATE
)
SELECT
    alert_day,
    info_cnt,
    warning_cnt,
    critical_cnt,
    total_alerts,
    (AVG(total_alerts) OVER (
        ORDER BY alert_day
        ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
    ))::NUMERIC(10, 2) AS rolling_3day_avg_alerts
FROM daily_alerts
ORDER BY alert_day DESC;