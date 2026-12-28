BEGIN;

CREATE TABLE public.chat_room_reads (
    room_id BIGINT NOT NULL,
    user_id UUID NOT NULL,
    last_read_message_id BIGINT NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT chat_room_reads_pkey PRIMARY KEY (room_id, user_id),
    CONSTRAINT chat_room_reads_room_fk
        FOREIGN KEY (room_id) REFERENCES public.chat_rooms (id) ON DELETE CASCADE,
    CONSTRAINT chat_room_reads_user_fk
        FOREIGN KEY (user_id) REFERENCES public.users (id) ON DELETE RESTRICT,
    CONSTRAINT chat_room_reads_last_read_id_ck
        CHECK (last_read_message_id >= 0)
);

CREATE INDEX chat_room_reads_user_idx
    ON public.chat_room_reads (user_id, room_id);

ALTER TABLE public.chat_room_reads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.chat_room_reads FROM PUBLIC, anon, authenticated;

COMMIT;
