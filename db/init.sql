-- init.sql: creates the tables and sample data of the fictional game store.
-- PostgreSQL runs this file automatically, but only on the first start,
-- while the data volume is still empty.

-- If any statement fails, nothing is saved (all or nothing).
BEGIN;

-- Parent table: one row per game studio.
CREATE TABLE developers (
    id   INTEGER PRIMARY KEY,
    name VARCHAR(100) NOT NULL UNIQUE
);

-- Child table: each game belongs to exactly one developer.
CREATE TABLE games (
    id           INTEGER PRIMARY KEY,
    name         VARCHAR(100) NOT NULL,
    price        DECIMAL(10, 2) NOT NULL CHECK (price >= 0),
    developer_id INTEGER NOT NULL REFERENCES developers (id)
);

-- Developers go first, because games refer to them.
INSERT INTO developers (id, name) VALUES
    (1,  'Anatolia Pixel Works'),
    (2,  'Blue Lantern Studio'),
    (3,  'Copper Fox Games'),
    (4,  'Bosphorus Interactive'),
    (5,  'Night Ferry Games'),
    (6,  'Paper Comet'),
    (7,  'Seven Hills Studio'),
    (8,  'Quiet Volcano'),
    (9,  'Tulip Engine Team'),
    (10, 'Wandering Robot');

INSERT INTO games (id, name, price, developer_id) VALUES
    (1,  'Caravan of Stars',     19.99, 1),
    (2,  'Cappadocia Skies',     14.50, 1),
    (3,  'Lantern Keeper',        9.99, 2),
    (4,  'Deep Harbor',          24.99, 2),
    (5,  'Foxfire Trail',        12.00, 3),
    (6,  'Strait Runner',         7.49, 4),
    (7,  'Bridge Builder 1973',  17.99, 4),
    (8,  'Midnight Crossing',    29.99, 5),
    (9,  'Origami Wars',          0.00, 6),
    (10, 'Comet Courier',        11.25, 6),
    (11, 'City of Seven Hills',  39.99, 7),
    (12, 'Ash and Silence',      21.00, 8),
    (13, 'Garden Protocol',       5.99, 9),
    (14, 'Lost Circuit',         15.75, 10),
    (15, 'Rust and Roses',       27.50, 10);

COMMIT;
