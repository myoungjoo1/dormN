BEGIN;

ALTER TABLE public.posts
    ADD COLUMN quantity_unit VARCHAR(10) NOT NULL DEFAULT 'PIECE';

ALTER TABLE public.posts
    ADD CONSTRAINT posts_quantity_unit_check
    CHECK (quantity_unit IN ('PIECE', 'SERVING'));

COMMIT;
