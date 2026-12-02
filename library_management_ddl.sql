
BEGIN;

CREATE SCHEMA IF NOT EXISTS library_management;
SET search_path TO library_management;

CREATE TABLE categories (
    category_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_name VARCHAR(100) NOT NULL UNIQUE,
    dewey_code VARCHAR(30) UNIQUE,
    description TEXT
);

CREATE TABLE members (
    member_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name VARCHAR(200) NOT NULL,
    email VARCHAR(254) NOT NULL UNIQUE,
    phone VARCHAR(40),
    joined_at DATE NOT NULL DEFAULT CURRENT_DATE,
    status VARCHAR(20) NOT NULL DEFAULT 'active',
    CONSTRAINT ck_members_name CHECK (length(btrim(full_name)) >= 2),
    CONSTRAINT ck_members_email CHECK (email LIKE '%_@_%._%'),
    CONSTRAINT ck_members_status CHECK (status IN ('active', 'suspended', 'inactive'))
);

CREATE TABLE books (
    book_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    title VARCHAR(500) NOT NULL,
    authors VARCHAR(1000) NOT NULL,
    isbn VARCHAR(17) NOT NULL UNIQUE,
    publication_year SMALLINT NOT NULL,
    category_id BIGINT,
    created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_books_category FOREIGN KEY (category_id)
        REFERENCES categories(category_id) ON UPDATE CASCADE ON DELETE SET NULL,
    CONSTRAINT ck_books_isbn CHECK (length(replace(isbn, '-', '')) IN (10, 13)),
    CONSTRAINT ck_books_year CHECK (publication_year BETWEEN 1450 AND 2100)
);

CREATE TABLE inventory (
    inventory_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    book_id BIGINT NOT NULL UNIQUE,
    total_copies INTEGER NOT NULL DEFAULT 0,
    available_copies INTEGER NOT NULL DEFAULT 0,
    shelf_location VARCHAR(100),
    CONSTRAINT fk_inventory_book FOREIGN KEY (book_id)
        REFERENCES books(book_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT ck_inventory_total CHECK (total_copies >= 0),
    CONSTRAINT ck_inventory_available CHECK (available_copies BETWEEN 0 AND total_copies)
);

CREATE TABLE book_copies (
    copy_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    book_id BIGINT NOT NULL,
    barcode VARCHAR(80) NOT NULL UNIQUE,
    acquired_at DATE NOT NULL DEFAULT CURRENT_DATE,
    copy_status VARCHAR(20) NOT NULL DEFAULT 'available',
    condition_note TEXT,
    CONSTRAINT fk_book_copies_book FOREIGN KEY (book_id)
        REFERENCES books(book_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT ck_book_copies_status CHECK
        (copy_status IN ('available', 'borrowed', 'reserved', 'lost', 'damaged', 'retired'))
);

CREATE TABLE borrowings (
    borrowing_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id BIGINT NOT NULL,
    copy_id BIGINT NOT NULL,
    borrowed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    due_date DATE NOT NULL,
    returned_at TIMESTAMP,
    CONSTRAINT fk_borrowings_member FOREIGN KEY (member_id)
        REFERENCES members(member_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT fk_borrowings_copy FOREIGN KEY (copy_id)
        REFERENCES book_copies(copy_id) ON UPDATE CASCADE ON DELETE RESTRICT,
    CONSTRAINT ck_borrowings_due_date CHECK (due_date >= borrowed_at::date),
    CONSTRAINT ck_borrowings_returned_at CHECK (returned_at IS NULL OR returned_at >= borrowed_at)
);

CREATE TABLE reviews (
    review_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id BIGINT NOT NULL,
    book_id BIGINT NOT NULL,
    rating SMALLINT NOT NULL,
    review_text VARCHAR(2000),
    reviewed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_reviews_member_book UNIQUE (member_id, book_id),
    CONSTRAINT fk_reviews_member FOREIGN KEY (member_id)
        REFERENCES members(member_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT fk_reviews_book FOREIGN KEY (book_id)
        REFERENCES books(book_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT ck_reviews_rating CHECK (rating BETWEEN 1 AND 5)
);

CREATE TABLE reservations (
    reservation_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id BIGINT NOT NULL,
    book_id BIGINT NOT NULL,
    reserved_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at TIMESTAMP,
    reservation_status VARCHAR(20) NOT NULL DEFAULT 'active',
    CONSTRAINT fk_reservations_member FOREIGN KEY (member_id)
        REFERENCES members(member_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT fk_reservations_book FOREIGN KEY (book_id)
        REFERENCES books(book_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT ck_reservations_status CHECK
        (reservation_status IN ('active', 'fulfilled', 'cancelled', 'expired')),
    CONSTRAINT ck_reservations_expiry CHECK (expires_at IS NULL OR expires_at >= reserved_at)
);

CREATE TABLE reading_history (
    history_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id BIGINT NOT NULL,
    book_id BIGINT NOT NULL,
    borrowing_id BIGINT NOT NULL UNIQUE,
    finished_at TIMESTAMP NOT NULL,
    CONSTRAINT fk_history_member FOREIGN KEY (member_id)
        REFERENCES members(member_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT fk_history_book FOREIGN KEY (book_id)
        REFERENCES books(book_id) ON UPDATE CASCADE ON DELETE CASCADE,
    CONSTRAINT fk_history_borrowing FOREIGN KEY (borrowing_id)
        REFERENCES borrowings(borrowing_id) ON UPDATE CASCADE ON DELETE CASCADE
);

CREATE INDEX ix_books_title ON books (title);
CREATE INDEX ix_books_category ON books (category_id);
CREATE INDEX ix_book_copies_book_status ON book_copies (book_id, copy_status);
CREATE INDEX ix_borrowings_member_due_date ON borrowings (member_id, due_date);
CREATE INDEX ix_reservations_book_status ON reservations (book_id, reservation_status);

CREATE UNIQUE INDEX uq_borrowings_active_copy ON borrowings (copy_id)
    WHERE returned_at IS NULL;

CREATE UNIQUE INDEX uq_reservations_active_member_book ON reservations (member_id, book_id)
    WHERE reservation_status = 'active';

CREATE OR REPLACE FUNCTION fn_sync_inventory_from_copy()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO inventory (book_id, total_copies, available_copies)
        VALUES (NEW.book_id, 1, CASE WHEN NEW.copy_status = 'available' THEN 1 ELSE 0 END)
        ON CONFLICT (book_id) DO UPDATE SET
            total_copies = inventory.total_copies + 1,
            available_copies = inventory.available_copies +
                CASE WHEN NEW.copy_status = 'available' THEN 1 ELSE 0 END;
        RETURN NEW;
    ELSIF TG_OP = 'DELETE' THEN
        UPDATE inventory SET total_copies = total_copies - 1,
            available_copies = available_copies - CASE WHEN OLD.copy_status = 'available' THEN 1 ELSE 0 END
        WHERE book_id = OLD.book_id;
        RETURN OLD;
    ELSIF NEW.copy_status IS DISTINCT FROM OLD.copy_status THEN
        UPDATE inventory SET available_copies = available_copies -
            CASE WHEN OLD.copy_status = 'available' THEN 1 ELSE 0 END +
            CASE WHEN NEW.copy_status = 'available' THEN 1 ELSE 0 END
        WHERE book_id = NEW.book_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_book_copies_sync_inventory
AFTER INSERT OR UPDATE OF copy_status OR DELETE ON book_copies
FOR EACH ROW EXECUTE FUNCTION fn_sync_inventory_from_copy();

CREATE OR REPLACE FUNCTION fn_check_copy_available()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM book_copies WHERE copy_id = NEW.copy_id AND copy_status = 'available') THEN
        RAISE EXCEPTION 'Copy % is not available for borrowing', NEW.copy_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_borrowings_check_copy_available
BEFORE INSERT ON borrowings FOR EACH ROW EXECUTE FUNCTION fn_check_copy_available();

CREATE OR REPLACE FUNCTION fn_update_copy_after_borrowing()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE book_copies SET copy_status = 'borrowed' WHERE copy_id = NEW.copy_id;
    ELSIF OLD.returned_at IS NULL AND NEW.returned_at IS NOT NULL THEN
        UPDATE book_copies SET copy_status = 'available' WHERE copy_id = NEW.copy_id;
        INSERT INTO reading_history (member_id, book_id, borrowing_id, finished_at)
        SELECT NEW.member_id, copy.book_id, NEW.borrowing_id, NEW.returned_at
        FROM book_copies AS copy WHERE copy.copy_id = NEW.copy_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_borrowings_update_copy
AFTER INSERT OR UPDATE OF returned_at ON borrowings
FOR EACH ROW EXECUTE FUNCTION fn_update_copy_after_borrowing();

CREATE OR REPLACE FUNCTION fn_check_review_reading_history()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM reading_history WHERE member_id = NEW.member_id AND book_id = NEW.book_id) THEN
        RAISE EXCEPTION 'A review requires completed reading history';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_reviews_require_reading_history
BEFORE INSERT OR UPDATE OF member_id, book_id ON reviews
FOR EACH ROW EXECUTE FUNCTION fn_check_review_reading_history();

COMMIT;
