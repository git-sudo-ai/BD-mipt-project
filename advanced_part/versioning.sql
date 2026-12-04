CREATE TABLE terminal_monitoring.payment_terminal_history (
    history_id     SERIAL PRIMARY KEY,
    terminal_id    INTEGER     NOT NULL,
    merchant_id    INTEGER     NOT NULL,
    bank_id        INTEGER     NOT NULL,
    firmware_id    INTEGER     NOT NULL,
    status         VARCHAR(20) NOT NULL,
    valid_from     TIMESTAMP   NOT NULL,
    valid_to       TIMESTAMP   NOT NULL DEFAULT CURRENT_TIMESTAMP,
    operation_type VARCHAR(10) NOT NULL CHECK (operation_type IN ('UPDATE', 'DELETE'))
);

CREATE OR REPLACE FUNCTION terminal_monitoring.fn_trg_save_payment_terminal_history()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_valid_from TIMESTAMP;
BEGIN
    IF TG_OP = 'DELETE'
       OR OLD.merchant_id <> NEW.merchant_id
       OR OLD.bank_id <> NEW.bank_id
       OR OLD.firmware_id <> NEW.firmware_id
       OR OLD.status <> NEW.status THEN
        SELECT MAX(valid_to)
        INTO v_valid_from
        FROM terminal_monitoring.payment_terminal_history
        WHERE terminal_id = OLD.terminal_id;

        IF v_valid_from IS NULL THEN
            v_valid_from := OLD.installed_dt::TIMESTAMP;
        END IF;

        INSERT INTO terminal_monitoring.payment_terminal_history (
            terminal_id, merchant_id, bank_id, firmware_id, status,
            valid_from, valid_to, operation_type
        )
        VALUES (
            OLD.terminal_id, OLD.merchant_id, OLD.bank_id, OLD.firmware_id, OLD.status,
            v_valid_from, CURRENT_TIMESTAMP, TG_OP
        );
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_payment_terminal_history
BEFORE UPDATE OR DELETE
ON terminal_monitoring.payment_terminal
FOR EACH ROW
EXECUTE FUNCTION terminal_monitoring.fn_trg_save_payment_terminal_history();

UPDATE terminal_monitoring.payment_terminal
SET firmware_id = 16,
    status = 'WARNING'
WHERE terminal_id = 7;

UPDATE terminal_monitoring.payment_terminal
SET merchant_id = 10,
    status = 'ONLINE'
WHERE terminal_id = 7;

INSERT INTO terminal_monitoring.payment_terminal (
    merchant_id, bank_id, firmware_id, serial_number, inventory_number, mac_address, status, installed_dt
)
VALUES (1, 1, 15, 'TEST-TERM-999', 'INV-TEST-999', 'AA:BB:CC:DD:EE:FF', 'ONLINE', '2026-10-01');

DELETE FROM terminal_monitoring.payment_terminal
WHERE serial_number = 'TEST-TERM-999';

SELECT
    history_id,
    terminal_id,
    merchant_id,
    bank_id,
    firmware_id,
    status,
    valid_from,
    valid_to,
    operation_type
FROM terminal_monitoring.payment_terminal_history
ORDER BY history_id;
