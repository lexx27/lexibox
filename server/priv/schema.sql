-- Times are Unix seconds (`unixepoch()`).

create table if not exists users (
  id text primary key,
  -- Stored trimmed and lower-cased (shared/account.normalise_email).
  email text not null unique,
  inserted_at integer not null default (unixepoch())
);

create table if not exists login_codes (
  id text primary key,
  user_id text not null references users (id) on delete cascade,
  code_hash text not null,
  expires_at integer not null,
  attempts integer not null default 0,
  consumed_at integer,
  inserted_at integer not null default (unixepoch())
);

create index if not exists login_codes_user_idx on login_codes (user_id, inserted_at);

create table if not exists sessions (
  id text primary key,
  user_id text not null references users (id) on delete cascade,
  token_hash text not null unique,
  expires_at integer not null
);

-- Every sign-in email sent, for the per-address limit.
create table if not exists auth_emails (
  email text not null,
  sent_at integer not null default (unixepoch())
);

create index if not exists auth_emails_email_idx on auth_emails (email, sent_at);

create table if not exists locations (
  id text primary key,
  name text not null check (trim(name) <> ''),
  -- A location with things in it can't be deleted (inventory.delete_location).
  parent_id text references locations (id) on delete restrict
);

create table if not exists items (
  id text primary key,
  name text not null check (trim(name) <> ''),
  notes text not null default '',
  location_id text not null references locations (id) on delete restrict,
  -- No longer used: photos live in `photos`. Kept because a database from
  -- before that still has a photo here, moved over at the end of this file.
  photo text
);

-- The labels that are on places. What's printed isn't kept: any number
-- can be printed. Deleting the place frees the label (an empty
-- `location_id`, the same as no row), so it can go on something else.
create table if not exists labels (
  number integer primary key,
  location_id text unique references locations (id) on delete set null
);

-- Receipts, warranties, manuals. `file` is its name in DATA_DIR/files,
-- `name` the one it was uploaded with. Deleting the item deletes these
-- rows, and the API deletes the files.
create table if not exists attachments (
  id text primary key,
  item_id text not null references items (id) on delete cascade,
  name text not null,
  file text not null
);

create index if not exists attachments_item_idx on attachments (item_id);

-- An item's photos, in DATA_DIR/photos. Kept in the order they were added
-- (`id`), and the first is the cover. Deleting the item deletes these rows,
-- and the API deletes the files.
create table if not exists photos (
  id integer primary key,
  item_id text not null references items (id) on delete cascade,
  file text not null unique
);

create index if not exists photos_item_idx on photos (item_id, id);

-- From when an item had one photo, in `items.photo`. Runs on every start
-- and does nothing once it's been done.
insert or ignore into photos (item_id, file)
  select id, photo from items where photo is not null;
update items set photo = null where photo is not null;

-- Who sees which places. Someone sees a place they were given, every
-- place inside it, and the things in all of them; nothing else
-- (shared/inventory.visible). Whoever makes a top-level place is given it.
create table if not exists access (
  user_id text not null references users (id) on delete cascade,
  location_id text not null references locations (id) on delete cascade,
  primary key (user_id, location_id)
);

-- From before access was per place, when everyone saw everything: give
-- everyone every top-level place, so nothing disappears. Only while
-- nobody has been given anything, so it happens once.
insert into access (user_id, location_id)
  select users.id, locations.id from users, locations
  where locations.parent_id is null
    and not exists (select 1 from access);
