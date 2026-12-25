-- Lock down public DormN business tables used only through FastAPI.
--
-- The FastAPI DATABASE_URL currently connects as postgres. All current public
-- DormN tables are owned by postgres, and this role has BYPASSRLS. This file
-- only revokes privileges from anon/authenticated and enables RLS; it does not
-- revoke or replace postgres/service_role permissions.
--
-- Apply as postgres (the current FastAPI DB role and table owner) or a
-- superuser. Default ACL changes below apply only to postgres; existing
-- supabase_admin defaults are intentionally untouched.
--
-- RLS is enabled with no policies for anon/authenticated. FastAPI remains
-- authorized as postgres; service_role permissions are intentionally untouched.
-- PostgreSQL has no default-RLS setting, so each future public table must
-- explicitly enable RLS in its creating migration.

BEGIN;

DO $$
DECLARE
    expected_relations TEXT[] := ARRAY[
        'chat_messages',
        'chat_room_members',
        'chat_rooms',
        'participations',
        'post_image_uploads',
        'posts',
        'settlements',
        'users'
    ];
    expected_sequences TEXT[] := ARRAY[
        'chat_messages_id_seq',
        'chat_rooms_id_seq',
        'participations_id_seq',
        'posts_id_seq',
        'settlements_id_seq'
    ];
    actual_relations TEXT[];
    actual_sequences TEXT[];
BEGIN
    SELECT array_agg(c.relname::TEXT ORDER BY c.relname)
    INTO actual_relations
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r', 'p', 'v', 'm', 'f');

    IF actual_relations IS DISTINCT FROM expected_relations THEN
        RAISE EXCEPTION
            'Public relations changed since review. Expected %, found %. Review the migration target list before applying.',
            expected_relations,
            actual_relations;
    END IF;

    SELECT array_agg(c.relname::TEXT ORDER BY c.relname)
    INTO actual_sequences
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind = 'S';

    IF actual_sequences IS DISTINCT FROM expected_sequences THEN
        RAISE EXCEPTION
            'Public sequences changed since review. Expected %, found %. Review the migration target list before applying.',
            expected_sequences,
            actual_sequences;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_class AS c
        JOIN pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relkind IN ('r', 'p')
          AND c.relowner <> 'postgres'::regrole
    ) THEN
        RAISE EXCEPTION
            'A public table is no longer owned by postgres. Review ownership and FastAPI access before applying.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_policies
        WHERE schemaname = 'public'
          AND tablename::TEXT = ANY (expected_relations)
    ) THEN
        RAISE EXCEPTION
            'A public business-table RLS policy was added since review. Review it before applying the lockdown.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_class AS c
        JOIN pg_namespace AS n ON n.oid = c.relnamespace
        CROSS JOIN LATERAL aclexplode(c.relacl) AS acl
        WHERE n.nspname = 'public'
          AND c.relkind IN ('r', 'p', 'S')
          AND acl.grantee = 0
    ) THEN
        RAISE EXCEPTION
            'A public table/sequence has an explicit PUBLIC grant. Review it before applying the lockdown.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_default_acl AS d
        CROSS JOIN LATERAL aclexplode(d.defaclacl) AS acl
        WHERE d.defaclobjtype IN ('r', 'S')
          AND d.defaclrole = 'postgres'::regrole
          AND (
              (d.defaclnamespace = 0
                  AND acl.grantee IN (0, 'anon'::regrole, 'authenticated'::regrole))
              OR (d.defaclnamespace = 'public'::regnamespace AND acl.grantee = 0)
          )
    ) THEN
        RAISE EXCEPTION
            'A postgres global/PUBLIC table or sequence default grant exists. Review it before applying the lockdown.';
    END IF;
END
$$;

REVOKE ALL PRIVILEGES ON TABLE
    public.chat_messages,
    public.chat_room_members,
    public.chat_rooms,
    public.participations,
    public.post_image_uploads,
    public.posts,
    public.settlements,
    public.users
FROM anon, authenticated;

REVOKE ALL PRIVILEGES ON SEQUENCE
    public.chat_messages_id_seq,
    public.chat_rooms_id_seq,
    public.participations_id_seq,
    public.posts_id_seq,
    public.settlements_id_seq
FROM anon, authenticated;

ALTER TABLE public.chat_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_room_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_rooms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.participations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.post_image_uploads ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

-- Existing public defaults grant all table privileges and sequence privileges
-- to anon/authenticated. Cover both roles that currently create public objects.
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
    REVOKE ALL PRIVILEGES ON TABLES FROM anon, authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
    REVOKE ALL PRIVILEGES ON SEQUENCES FROM anon, authenticated;

COMMIT;
