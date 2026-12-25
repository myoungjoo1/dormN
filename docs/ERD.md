# DormN ERD 및 현재 Supabase 스키마

이 문서는 2026-12-24 현재 연결된 Supabase PostgreSQL의 시스템 카탈로그를 읽기 전용으로 확인해 작성했다. 행 데이터, 계좌 값, 토큰, 비밀 설정 값은 포함하지 않는다. 전체 DDL 스냅샷은 [`db/schema.sql`](../db/schema.sql)에 있다. 이 문서와 SQL 파일은 구조 기록이며 migration으로 실행하지 않았다.

## 관계

```mermaid
erDiagram
    AUTH_USERS ||--|| USERS : identity
    USERS ||--o{ POSTS : authors
    USERS ||--o{ PARTICIPATIONS : joins
    POSTS ||--o{ PARTICIPATIONS : has
    PARTICIPATIONS ||--o| SETTLEMENTS : settles
    USERS ||--o{ POST_IMAGE_UPLOADS : uploads
    POSTS ||--o| POST_IMAGE_UPLOADS : claims
    POSTS ||--o| CHAT_ROOMS : group_room
    CHAT_ROOMS ||--o{ CHAT_ROOM_MEMBERS : has
    USERS ||--o{ CHAT_ROOM_MEMBERS : joins
    CHAT_ROOMS ||--o{ CHAT_MESSAGES : contains
    USERS ||--o{ CHAT_MESSAGES : sends
    USERS ||--o| USER_SETTLEMENT_ACCOUNTS : owns
    POSTS ||--o| POST_SETTLEMENT_ACCOUNTS : uses
    USERS ||--o| LOCATION_VERIFICATIONS : verifies
```

`users.id`는 `auth.users.id`와 같은 UUID다. 게시글, 참여, 정산, 채팅방과 메시지 식별자는 BIGINT identity다. 계좌와 위치 인증 테이블은 `dormn_private` schema에 있다.

## 테이블과 주요 제약

| 테이블 | 컬럼 | 주요 제약 및 용도 |
| --- | --- | --- |
| `public.users` | `id UUID`, `kakao_id TEXT?`, `room_number VARCHAR(20)?`, `dorm_verified BOOLEAN`, `dorm_verified_at TIMESTAMPTZ?`, `created_at TIMESTAMPTZ` | PK `id`; `auth.users(id)` FK `RESTRICT`; `kakao_id`, `room_number` UNIQUE; 호실 형식 CHECK. 호실은 nullable이며 DB에 컬럼이 있다는 사실이 앱의 호실 등록 절차를 뜻하지 않는다. |
| `public.posts` | `id BIGINT identity`, `author_id UUID`, `product_name VARCHAR(200)`, `product_url TEXT?`, `image_url TEXT?`, `total_price INTEGER`, `total_quantity INTEGER`, `host_quantity INTEGER`, `deadline TIMESTAMPTZ`, `pickup_location VARCHAR(200)`, `shortfall_policy VARCHAR(30)`, `status VARCHAR(30)`, `created_at TIMESTAMPTZ` | PK; author FK `RESTRICT`; 가격·수량 양수, host 수량 범위, 미달 정책 및 거래 상태 CHECK. |
| `public.participations` | `id BIGINT identity`, `post_id BIGINT`, `user_id UUID`, `quantity INTEGER`, `created_at TIMESTAMPTZ`, `pickup_completed_at TIMESTAMPTZ?` | PK; post FK `CASCADE`, user FK `RESTRICT`; quantity ≥ 1; `(post_id,user_id)` UNIQUE. |
| `public.settlements` | `id BIGINT identity`, `participation_id BIGINT`, `amount INTEGER`, `payment_status VARCHAR(20)`, `sent_at TIMESTAMPTZ?`, `confirmed_at TIMESTAMPTZ?`, `created_at TIMESTAMPTZ` | PK; participation FK `CASCADE` 및 UNIQUE; amount ≥ 0; 상태는 `UNPAID`, `SENT`, `CONFIRMED`. |
| `public.post_image_uploads` | `id UUID`, `user_id UUID`, `storage_path TEXT`, `content_type VARCHAR(32)`, `size_bytes INTEGER`, `expires_at TIMESTAMPTZ`, `claimed_post_id BIGINT?`, `claimed_at TIMESTAMPTZ?`, `created_at TIMESTAMPTZ` | PK; user FK `CASCADE`, claimed post FK `RESTRICT`; 경로 UNIQUE, claimed post UNIQUE; JPEG/PNG/WEBP 및 5 MiB 제한; 만료 시각과 claim 컬럼 쌍 CHECK. |
| `public.chat_rooms` | `id BIGINT identity`, `room_type VARCHAR(10)`, `post_id BIGINT?`, `dm_user_a UUID?`, `dm_user_b UUID?`, `created_at TIMESTAMPTZ` | PK; post 및 두 사용자 FK `RESTRICT`; GROUP/DM별 컬럼 조합 CHECK; GROUP post와 정렬된 DM 사용자 쌍에 partial UNIQUE index. |
| `public.chat_room_members` | `room_id BIGINT`, `user_id UUID`, `joined_at TIMESTAMPTZ` | `(room_id,user_id)` PK; room FK `CASCADE`, user FK `RESTRICT`; 사용자별 목록 index. |
| `public.chat_messages` | `id BIGINT identity`, `room_id BIGINT`, `sender_id UUID?`, `message_type VARCHAR(10)`, `body TEXT`, `created_at TIMESTAMPTZ`, `deleted_at TIMESTAMPTZ?` | PK; room FK `CASCADE`, sender FK `RESTRICT`; USER/SYSTEM 및 sender 조합 CHECK; 본문 1–2000자, 공백만인 본문 금지. `(room_id,id DESC)` cursor index. 삭제는 `deleted_at` soft delete. |
| `dormn_private.user_settlement_accounts` | `user_id UUID`, `bank_name VARCHAR(100)`, `account_number VARCHAR(100)`, `account_holder_name VARCHAR(100)`, `created_at TIMESTAMPTZ`, `updated_at TIMESTAMPTZ` | `user_id` PK/FK `CASCADE`; 세 문자열은 trim 전후 동일하고 비어 있지 않도록 CHECK. |
| `dormn_private.post_settlement_accounts` | `post_id BIGINT`, `bank_name VARCHAR(100)`, `account_number VARCHAR(100)`, `account_holder_name VARCHAR(100)`, `registered_at TIMESTAMPTZ` | `post_id` PK/FK `CASCADE`; 계좌 문자열 CHECK. |
| `dormn_private.location_verifications` | `user_id UUID`, `verification_date DATE?`, `status VARCHAR(30)`, `valid_check_count INTEGER`, `first_valid_at TIMESTAMPTZ?`, `last_valid_at TIMESTAMPTZ?`, `last_check_at TIMESTAMPTZ?`, `completed_at TIMESTAMPTZ?`, `updated_at TIMESTAMPTZ` | `user_id` PK/FK `CASCADE`; 상태 CHECK (`NOT_STARTED`, `IN_PROGRESS`, `COMPLETED`, `OUT_OF_RANGE`, `EXPIRED`); 확인 횟수 ≥ 0. |

`?`는 nullable 컬럼이다. 나머지 컬럼은 NOT NULL이며, 실제 DEFAULT는 DDL 스냅샷에 기록했다.

## 인덱스

PK와 UNIQUE 제약에서 생성되는 인덱스 외의 현재 인덱스:

- `post_image_uploads_unclaimed_expiry_idx (expires_at) WHERE claimed_post_id IS NULL`
- `chat_rooms_group_post_uq (post_id) WHERE room_type = 'GROUP'` UNIQUE
- `chat_rooms_dm_pair_uq (dm_user_a, dm_user_b) WHERE room_type = 'DM'` UNIQUE
- `chat_room_members_user_idx (user_id, room_id)`
- `chat_messages_room_cursor_idx (room_id, id DESC)`

## RLS와 DB 권한 관찰

현재 `pg_policies`에는 `public`, `dormn_private` 정책이 없다.

- RLS 활성화: `post_image_uploads`, `chat_rooms`, `chat_room_members`, `chat_messages`, `dormn_private`의 세 테이블.
- RLS 비활성화: `users`, `posts`, `participations`, `settlements`.
- DB 카탈로그에서 `anon`과 `authenticated`는 위 네 핵심 public 테이블과 `post_image_uploads`에 전체 테이블 권한(SELECT/INSERT/UPDATE/DELETE 등)을 갖는다. `dormn_private` 테이블에는 해당 권한이 없다.

따라서 public schema가 Supabase Data API에 노출되어 있으면, 핵심 네 테이블은 RLS 없이 anon/authenticated 직접 접근이 가능한 상태다. 실제 Data API 노출 schema 설정은 이번 카탈로그 조회에서 확인되지 않았다. 배포 전에 Supabase API 노출 설정과 최소 권한/RLS 적용 여부를 운영 담당자가 확인해야 한다. 이 작업에서는 DB 권한이나 RLS 정책을 변경하지 않았다.

## Migration 메모

`db/migrations/001_reset_dev_to_auth_uuid.sql`은 기존 데이터를 확인한 뒤 public 핵심 테이블을 DROP/재생성하는 개발 DB 전용 파괴적 초기화 파일이다. 운영 DB나 공유 DB에 적용하면 안 된다. 이 파일을 포함한 기존 migration은 이번 작업에서 수정하거나 실행하지 않았다. `schema.sql`과 migration 전체를 함께 재적용하는 절차도 검증하지 않았다.
