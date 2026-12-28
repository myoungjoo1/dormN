BEGIN;

ALTER TABLE public.participations
    ADD COLUMN removed_at TIMESTAMPTZ,
    ADD COLUMN removed_by UUID,
    ADD COLUMN removed_chat_message_id BIGINT,
    ADD CONSTRAINT participations_removed_by_fkey
        FOREIGN KEY (removed_by) REFERENCES public.users (id) ON DELETE RESTRICT,
    ADD CONSTRAINT participations_removal_fields_check CHECK (
        (removed_at IS NULL AND removed_by IS NULL AND removed_chat_message_id IS NULL)
        OR (removed_at IS NOT NULL AND removed_by IS NOT NULL AND removed_chat_message_id IS NOT NULL)
    );

CREATE INDEX participations_active_post_idx
    ON public.participations (post_id, created_at, id)
    WHERE removed_at IS NULL;

COMMIT;
