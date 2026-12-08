
CREATE TABLE tenants (
    tenant_id INT AUTO_INCREMENT PRIMARY KEY,
    first_name VARCHAR(100) NOT NULL,
    last_name VARCHAR(100) NOT NULL,
    email VARCHAR(150) UNIQUE,
    contact_number VARCHAR(20),
    address VARCHAR(255),
    emergency_contact VARCHAR(100),
    date_registered DATE DEFAULT (CURRENT_DATE),
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
-- TABLE 2: USERS
CREATE TABLE users (
    user_id INT AUTO_INCREMENT PRIMARY KEY,
    tenant_id INT NULL,
    username VARCHAR(50) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    role ENUM('ADMIN', 'STAFF', 'TENANT') NOT NULL,
    account_status ENUM('ACTIVE', 'INACTIVE') DEFAULT 'ACTIVE',
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (tenant_id)
        REFERENCES tenants(tenant_id)
        ON DELETE RESTRICT,
    CHECK (
        (role = 'TENANT' AND tenant_id IS NOT NULL)
        OR
        (role IN ('ADMIN', 'STAFF') AND tenant_id IS NULL)
    )
);
-- TABLE 3: STAFF PROFILES
CREATE TABLE staff_profiles (
    staff_id INT AUTO_INCREMENT PRIMARY KEY,
    user_id INT NOT NULL UNIQUE,
    full_name VARCHAR(150) NOT NULL,
    contact_number VARCHAR(20),
    position VARCHAR(50),
    date_hired DATE,
    FOREIGN KEY (user_id)
        REFERENCES users(user_id)
        ON DELETE RESTRICT
);
-- TABLE 4: ROOMS
CREATE TABLE rooms (
    room_id INT AUTO_INCREMENT PRIMARY KEY,
    room_number VARCHAR(20) NOT NULL UNIQUE,
    room_type VARCHAR(50),
    capacity INT NOT NULL,
    monthly_rate DECIMAL(10,2) NOT NULL,
    room_status ENUM('AVAILABLE', 'OCCUPIED', 'MAINTENANCE')
        DEFAULT 'AVAILABLE',
    CHECK (capacity > 0),
    CHECK (monthly_rate >= 0)
);
-- TABLE 5: LEASES
CREATE TABLE leases (
    lease_id INT AUTO_INCREMENT PRIMARY KEY,
    tenant_id INT NOT NULL,
    room_id INT NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE NULL,
    deposit DECIMAL(10,2) DEFAULT 0,
    lease_status ENUM('ACTIVE', 'ENDED') DEFAULT 'ACTIVE',
    -- Only one active lease per tenant
    active_tenant_id INT GENERATED ALWAYS AS
        (CASE
            WHEN lease_status = 'ACTIVE' THEN tenant_id
            ELSE NULL
        END) STORED,
    UNIQUE (active_tenant_id),
    FOREIGN KEY (tenant_id)
        REFERENCES tenants(tenant_id),
    FOREIGN KEY (room_id)
        REFERENCES rooms(room_id),
    CHECK (deposit >= 0),
    CHECK (end_date IS NULL OR end_date >= start_date)
);
-- TABLE 6: BILLS
CREATE TABLE bills (
    bill_id INT AUTO_INCREMENT PRIMARY KEY,
    lease_id INT NOT NULL,
    billing_month DATE NOT NULL,
    amount_due DECIMAL(10,2) NOT NULL,
    due_date DATE NOT NULL,
    bill_status ENUM('UNPAID', 'PARTIAL', 'PAID')
        DEFAULT 'UNPAID',
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (lease_id, billing_month),
    FOREIGN KEY (lease_id)
        REFERENCES leases(lease_id),
    CHECK (amount_due >= 0)
);
-- TABLE 7: BILL LATE FEES
CREATE TABLE bill_late_fees (
    late_fee_id INT AUTO_INCREMENT PRIMARY KEY,
    bill_id INT NOT NULL UNIQUE,
    fee_amount DECIMAL(10,2) NOT NULL,
    applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (bill_id)
        REFERENCES bills(bill_id),
    CHECK (fee_amount > 0)
);
-- TABLE 8: PAYMENTS
CREATE TABLE payments (
    payment_id INT AUTO_INCREMENT PRIMARY KEY,
    bill_id INT NOT NULL,
    amount_paid DECIMAL(10,2) NOT NULL,
    payment_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    payment_method ENUM(
        'CASH',
        'GCASH',
        'BANK_TRANSFER'
    ) NOT NULL,
    reference_number VARCHAR(100),
    received_by INT NOT NULL,
    FOREIGN KEY (bill_id)
        REFERENCES bills(bill_id),
    FOREIGN KEY (received_by)
        REFERENCES users(user_id),
    CHECK (amount_paid > 0)
);
-- TABLE 9: AUDIT LOGS
CREATE TABLE audit_logs (
    log_id INT AUTO_INCREMENT PRIMARY KEY,
    user_id INT,
    action_description VARCHAR(255) NOT NULL,
    action_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (user_id)
        REFERENCES users(user_id)
        ON DELETE SET NULL
);


-- FUNCTION: fn_bill_balance
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE FUNCTION fn_bill_balance(p_bill_id INT)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    RETURN (SELECT b.amount_due
        + COALESCE((SELECT fee_amount FROM bill_late_fees WHERE bill_id = p_bill_id), 0)
        - COALESCE((SELECT SUM(amount_paid) FROM payments WHERE bill_id = p_bill_id), 0)
        FROM bills b WHERE b.bill_id = p_bill_id);
END //
DELIMITER ;

-- FUNCTION: fn_bill_status
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE FUNCTION fn_bill_status(p_bill_id INT)
RETURNS VARCHAR(20)
READS SQL DATA
BEGIN
    DECLARE v_total DECIMAL(10,2);
    DECLARE v_paid DECIMAL(10,2);
    SELECT amount_due + COALESCE(
        (SELECT fee_amount
         FROM bill_late_fees
         WHERE bill_id = p_bill_id), 0
    )
    INTO v_total
    FROM bills
    WHERE bill_id = p_bill_id;
    SELECT COALESCE(SUM(amount_paid), 0)
    INTO v_paid
    FROM payments
    WHERE bill_id = p_bill_id;
    IF v_paid = 0 THEN
        RETURN 'UNPAID';
    ELSEIF v_paid >= v_total THEN
        RETURN 'PAID';
    ELSE
        RETURN 'PARTIAL';
    END IF;
END //
DELIMITER ;

-- TRIGGER: trg_check_room_capacity
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE TRIGGER trg_check_room_capacity
BEFORE INSERT ON leases
FOR EACH ROW
BEGIN
    DECLARE v_capacity INT;
    DECLARE v_occupied INT;
    SELECT capacity
    INTO v_capacity
    FROM rooms
    WHERE room_id = NEW.room_id;
    SELECT COUNT(*)
    INTO v_occupied
    FROM leases
    WHERE room_id = NEW.room_id
      AND lease_status = 'ACTIVE';
    IF v_occupied >= v_capacity THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Room capacity is already full!';
    END IF;
END //
DELIMITER ;

-- TRIGGER: trg_check_unpaid_bills
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE TRIGGER trg_check_unpaid_bills
BEFORE UPDATE ON leases
FOR EACH ROW
BEGIN
    IF OLD.lease_status = 'ACTIVE'
       AND NEW.lease_status = 'ENDED' THEN
        IF EXISTS (
            SELECT 1
            FROM bills b
            WHERE b.lease_id = OLD.lease_id
              AND fn_bill_balance(b.bill_id) > 0
        ) THEN
            SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT =
            'Cannot end lease. Tenant has unpaid bills!';
        END IF;
        SET NEW.end_date = COALESCE(NEW.end_date, CURDATE());
    END IF;
END //
DELIMITER ;

-- TRIGGER: trg_check_active_lease
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE TRIGGER trg_check_active_lease
BEFORE INSERT ON bills
FOR EACH ROW
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM leases
        WHERE lease_id = NEW.lease_id
          AND lease_status = 'ACTIVE'
    ) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT =
        'Cannot generate bill for inactive lease!';
    END IF;
END //
DELIMITER ;

-- TRIGGER: trg_check_payment
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE TRIGGER trg_check_payment
BEFORE INSERT ON payments
FOR EACH ROW
BEGIN
    DECLARE v_balance DECIMAL(10,2);
    SET v_balance = fn_bill_balance(NEW.bill_id);
    IF NEW.amount_paid <= 0 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Payment must be greater than zero!';
    END IF;
    IF NEW.amount_paid > v_balance THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT =
        'Payment exceeds the remaining bill balance!';
    END IF;
END //
DELIMITER ;

-- TRIGGER: trg_update_bill_status
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE TRIGGER trg_update_bill_status
AFTER INSERT ON payments
FOR EACH ROW
BEGIN
    UPDATE bills
    SET bill_status = fn_bill_status(NEW.bill_id)
    WHERE bill_id = NEW.bill_id;
END //
DELIMITER ;

-- PROCEDURE: sp_generate_bill
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE PROCEDURE sp_generate_bill(
    IN p_lease_id INT,
    IN p_billing_month DATE,
    IN p_due_date DATE
)
BEGIN
    DECLARE v_amount DECIMAL(10,2);
    DECLARE v_status VARCHAR(20);
    SELECT l.lease_status, r.monthly_rate
    INTO v_status, v_amount
    FROM leases l
    JOIN rooms r ON l.room_id = r.room_id
    WHERE l.lease_id = p_lease_id;
    IF v_status <> 'ACTIVE' THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Lease is not active!';
    END IF;
    INSERT INTO bills (
        lease_id,
        billing_month,
        amount_due,
        due_date
    )
    VALUES (
        p_lease_id,
        DATE_FORMAT(p_billing_month, '%Y-%m-01'),
        v_amount,
        p_due_date
    );
END //
DELIMITER ;

-- PROCEDURE: sp_apply_late_fees
-- DELIMITER // sa unahan, END // sa dulo, tapos DELIMITER ;
DELIMITER //
CREATE PROCEDURE sp_apply_late_fees()
BEGIN
    INSERT INTO bill_late_fees (bill_id, fee_amount)
    SELECT
        b.bill_id,
        ROUND(b.amount_due * 0.05, 2)
    FROM bills b
    WHERE b.due_date < CURDATE()
      AND b.bill_status <> 'PAID'
      AND b.amount_due > 0
      AND NOT EXISTS (
          SELECT 1
          FROM bill_late_fees lf
          WHERE lf.bill_id = b.bill_id
      );
    UPDATE bills b
    SET b.bill_status = fn_bill_status(b.bill_id)
    WHERE EXISTS (
        SELECT 1
        FROM bill_late_fees lf
        WHERE lf.bill_id = b.bill_id
    );
END //
DELIMITER ;

-- SAMPLE DATA (walang DELIMITER dito)

-- SAMPLE TENANTS
INSERT INTO tenants
(first_name, last_name, email, contact_number, address)
VALUES
('Juan', 'Dela Cruz', 'juan@gmail.com', '09171234567', 'Cebu City'),
('Maria', 'Santos', 'maria@gmail.com', '09181234567', 'Mandaue City'),
('Pedro', 'Reyes', 'pedro@gmail.com', '09191234567', 'Lapu-Lapu City');
-- SAMPLE USERS
-- Replace password_hash values with actual bcrypt hashes
INSERT INTO users
(tenant_id, username, password_hash, role)
VALUES
(NULL, 'admin', 'REPLACE_WITH_BCRYPT_HASH', 'ADMIN'),
(NULL, 'staff01', 'REPLACE_WITH_BCRYPT_HASH', 'STAFF'),
(1, 'juan', 'REPLACE_WITH_BCRYPT_HASH', 'TENANT'),
(2, 'maria', 'REPLACE_WITH_BCRYPT_HASH', 'TENANT'),
(3, 'pedro', 'REPLACE_WITH_BCRYPT_HASH', 'TENANT');
-- SAMPLE STAFF
INSERT INTO staff_profiles
(user_id, full_name, contact_number, position, date_hired)
VALUES
(2, 'John Employee', '09201234567', 'Caretaker', '2026-01-10');
-- SAMPLE ROOMS
INSERT INTO rooms
(room_number, room_type, capacity, monthly_rate)
VALUES
('101', 'Single Room', 1, 3500.00),
('102', 'Shared Room', 2, 2500.00),
('103', 'Shared Room', 3, 2000.00),
('104', 'Single Room', 1, 4000.00);
-- SAMPLE LEASES
INSERT INTO leases
(tenant_id, room_id, start_date, deposit)
VALUES
(1, 1, '2026-11-01', 3500.00),
(2, 2, '2026-11-01', 2500.00),
(3, 3, '2026-11-01', 2000.00);
-- GENERATE SAMPLE BILLS
CALL sp_generate_bill(1, '2026-12-01', '2026-12-10');
CALL sp_generate_bill(2, '2026-12-01', '2026-12-10');
CALL sp_generate_bill(3, '2026-12-01', '2026-12-10');
-- SAMPLE PAYMENTS
INSERT INTO payments
(bill_id, amount_paid, payment_method, reference_number, received_by)
VALUES
(1, 3500.00, 'GCASH', 'GCASH-10001', 2),
(2, 1000.00, 'CASH', NULL, 2);
-- SAMPLE AUDIT LOGS
INSERT INTO audit_logs
(user_id, action_description)
VALUES
(1, 'Admin logged into the system'),
(2, 'Staff registered a new tenant'),
(2, 'Staff recorded tenant payment');

