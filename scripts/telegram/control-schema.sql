CREATE TABLE telegram_operator (
  singleton  INTEGER PRIMARY KEY CHECK (singleton = 1),
  user_id    TEXT NOT NULL CHECK (length(user_id) BETWEEN 1 AND 15 AND user_id GLOB '[1-9]*' AND user_id NOT GLOB '*[^0-9]*'
                                  AND user_id <> '1087968824'),
  event_id   INTEGER NOT NULL REFERENCES events(id)
) STRICT;
CREATE TRIGGER telegram_operator_no_delete BEFORE DELETE ON telegram_operator
  BEGIN SELECT RAISE(ABORT, 'the operator row is replaced, never deleted'); END;

CREATE TABLE telegram_bots (
  bot_id        TEXT PRIMARY KEY CHECK (length(bot_id) BETWEEN 1 AND 15 AND bot_id GLOB '[1-9]*' AND bot_id NOT GLOB '*[^0-9]*'),
  username      TEXT NOT NULL UNIQUE COLLATE NOCASE CHECK (length(username) BETWEEN 5 AND 32 AND username NOT GLOB '*[^A-Za-z0-9_]*'),
  display       TEXT NOT NULL DEFAULT '' CHECK (length(display) <= 64),
  kind          TEXT NOT NULL CHECK (kind IN ('two_way','send_only')),
  role          TEXT NOT NULL CHECK (role IN ('main','bridge','monitor','relay')),
  is_primary    INTEGER NOT NULL DEFAULT 0 CHECK (is_primary IN (0,1)),
  secret_slot   TEXT NOT NULL UNIQUE,
  token_fp      TEXT NOT NULL CHECK (length(token_fp) = 16 AND token_fp NOT GLOB '*[^0-9a-f]*'),
  enabled       INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0,1)),
  bridge_root   TEXT UNIQUE CHECK (bridge_root IS NULL OR bridge_root = 'bridge' OR bridge_root = 'bridge-' || bot_id),
  created_event INTEGER NOT NULL REFERENCES events(id),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  CHECK (secret_slot = 'TELEGRAM_BOT_TOKEN_' || bot_id),
  CHECK ((kind = 'two_way') = (bridge_root IS NOT NULL)),
  CHECK (is_primary = 0 OR (kind = 'two_way' AND enabled = 1)),
  CHECK (role <> 'monitor' OR kind = 'send_only'),
  CHECK (role <> 'main' OR kind = 'two_way')
) STRICT;
CREATE UNIQUE INDEX telegram_bots_one_primary ON telegram_bots(is_primary) WHERE is_primary = 1;
CREATE UNIQUE INDEX telegram_bots_one_per_role ON telegram_bots(role) WHERE role IN ('main','monitor','relay');
CREATE TRIGGER telegram_bots_root_immutable BEFORE UPDATE OF bridge_root ON telegram_bots
  WHEN NEW.bridge_root IS NOT OLD.bridge_root
  BEGIN SELECT RAISE(ABORT, 'a bridge root never changes hands'); END;

CREATE TABLE telegram_bot_reservations (
  bot_id        TEXT PRIMARY KEY CHECK (length(bot_id) BETWEEN 1 AND 15 AND bot_id GLOB '[1-9]*' AND bot_id NOT GLOB '*[^0-9]*'),
  role          TEXT NOT NULL CHECK (role IN ('bridge','notice','relay')),
  pending       INTEGER NOT NULL DEFAULT 0 CHECK (pending IN (0,1)),
  source        TEXT NOT NULL CHECK (source IN ('bots.json','repo-env')),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  CHECK (pending = 0 OR (role IN ('bridge','notice') AND source = 'bots.json'))
) STRICT;
CREATE UNIQUE INDEX telegram_bot_reservations_one_per_role ON telegram_bot_reservations(role) WHERE role IN ('notice','relay');
CREATE TRIGGER telegram_bot_reservations_no_update BEFORE UPDATE ON telegram_bot_reservations
  BEGIN SELECT RAISE(ABORT, 'a reservation is removed and re-added, never edited'); END;
CREATE TRIGGER telegram_bot_reservations_held_ins BEFORE INSERT ON telegram_bot_reservations
  WHEN EXISTS (SELECT 1 FROM telegram_bots b WHERE b.bot_id = NEW.bot_id OR (NEW.role = 'relay' AND b.role = 'relay'))
  BEGIN SELECT RAISE(ABORT, 'this bot id or role is already held by a bot row'); END;
CREATE TRIGGER telegram_bots_reserved_ins BEFORE INSERT ON telegram_bots
  WHEN EXISTS (SELECT 1 FROM telegram_bot_reservations r WHERE r.bot_id = NEW.bot_id OR (NEW.role = 'relay' AND r.role = 'relay'))
  BEGIN SELECT RAISE(ABORT, 'this bot id or role is reserved by another role'); END;
CREATE TRIGGER telegram_bots_reserved_upd BEFORE UPDATE OF bot_id, role ON telegram_bots
  WHEN EXISTS (SELECT 1 FROM telegram_bot_reservations r WHERE r.bot_id = NEW.bot_id OR (NEW.role = 'relay' AND r.role = 'relay'))
  BEGIN SELECT RAISE(ABORT, 'this bot id or role is reserved by another role'); END;

CREATE TABLE telegram_chats (
  bot_id        TEXT NOT NULL REFERENCES telegram_bots(bot_id) ON DELETE RESTRICT,
  chat_id       TEXT NOT NULL CHECK (length(chat_id) BETWEEN 1 AND 17
                  AND (chat_id GLOB '[1-9]*' OR chat_id GLOB '-[1-9]*')
                  AND substr(chat_id, 2) NOT GLOB '*[^0-9]*'
                  AND chat_id <> '1087968824'),
  kind          TEXT NOT NULL CHECK (kind IN ('private','group','supergroup')),
  title         TEXT NOT NULL DEFAULT '' CHECK (length(title) <= 128),
  is_forum      INTEGER NOT NULL DEFAULT 0 CHECK (is_forum IN (0,1)),
  require_mention INTEGER NOT NULL DEFAULT 1 CHECK (require_mention IN (0,1)),
  member_chat   INTEGER NOT NULL DEFAULT 0 CHECK (member_chat IN (0,1)),
  reply_mode    INTEGER NOT NULL DEFAULT 0 CHECK (reply_mode IN (0,1)),
  unbound_topics TEXT NOT NULL DEFAULT 'ignore' CHECK (unbound_topics IN ('ignore','general')),
  enabled       INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0,1)),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bot_id, chat_id),
  CHECK ((kind = 'private') = (substr(chat_id, 1, 1) <> '-')),
  CHECK (kind <> 'private' OR (is_forum = 0 AND member_chat = 0 AND reply_mode = 0)),
  CHECK (is_forum = 0 OR kind = 'supergroup')
) STRICT;
CREATE TRIGGER telegram_chats_key_immutable BEFORE UPDATE OF bot_id, chat_id, kind ON telegram_chats
  WHEN NEW.bot_id IS NOT OLD.bot_id OR NEW.chat_id IS NOT OLD.chat_id OR NEW.kind IS NOT OLD.kind
  BEGIN SELECT RAISE(ABORT, 'a chat key is removed and re-added, never edited'); END;

CREATE TABLE telegram_grants (
  bot_id        TEXT NOT NULL,
  chat_id       TEXT NOT NULL,
  subject       TEXT NOT NULL,
  tier          TEXT NOT NULL CHECK (tier IN ('observe','approve','full')),
  tool_prompts  INTEGER NOT NULL DEFAULT 0 CHECK (tool_prompts IN (0,1)),
  scope_repo    TEXT NOT NULL DEFAULT '*' CHECK (length(scope_repo) BETWEEN 1 AND 200 AND scope_repo = lower(scope_repo)),
  display       TEXT NOT NULL DEFAULT '' CHECK (length(display) <= 64),
  expires_at    TEXT CHECK (expires_at IS NULL OR (length(expires_at) = 20 AND strftime('%Y-%m-%dT%H:%M:%SZ', expires_at) IS expires_at)),
  granted_event INTEGER NOT NULL REFERENCES events(id),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bot_id, chat_id, subject),
  FOREIGN KEY (bot_id, chat_id) REFERENCES telegram_chats(bot_id, chat_id) ON DELETE CASCADE,
  CHECK (subject = 'members'
         OR (subject GLOB 'user:[1-9]*' AND length(subject) BETWEEN 6 AND 20 AND substr(subject, 6) NOT GLOB '*[^0-9]*')),
  CHECK (subject <> 'user:1087968824'),
  CHECK (subject <> 'members' OR (tier = 'observe' AND substr(chat_id, 1, 1) = '-')),
  CHECK (substr(chat_id, 1, 1) = '-' OR subject = 'user:' || chat_id),
  CHECK (tool_prompts = 0 OR (tier IN ('approve','full') AND subject GLOB 'user:*' AND substr(chat_id, 1, 1) <> '-'))
) STRICT;
CREATE TRIGGER telegram_grants_not_operator_ins BEFORE INSERT ON telegram_grants
  WHEN NEW.subject = 'user:' || (SELECT user_id FROM telegram_operator)
  BEGIN SELECT RAISE(ABORT, 'the operator is not a grantable tier'); END;
CREATE TRIGGER telegram_grants_not_operator_upd BEFORE UPDATE ON telegram_grants
  WHEN NEW.subject = 'user:' || (SELECT user_id FROM telegram_operator)
  BEGIN SELECT RAISE(ABORT, 'the operator is not a grantable tier'); END;
CREATE TRIGGER telegram_grants_key_immutable BEFORE UPDATE OF bot_id, chat_id, subject ON telegram_grants
  WHEN NEW.bot_id IS NOT OLD.bot_id OR NEW.chat_id IS NOT OLD.chat_id OR NEW.subject IS NOT OLD.subject
  BEGIN SELECT RAISE(ABORT, 'a grant key is revoked and re-granted, never edited'); END;
CREATE TRIGGER telegram_grants_last_routed_del BEFORE DELETE ON telegram_grants
  WHEN EXISTS (SELECT 1 FROM notification_routes r WHERE r.bot_id = OLD.bot_id AND r.chat_id = OLD.chat_id)
   AND NOT EXISTS (SELECT 1 FROM telegram_grants g WHERE g.bot_id = OLD.bot_id AND g.chat_id = OLD.chat_id AND g.subject <> OLD.subject)
  BEGIN SELECT RAISE(ABORT, 'a route names this chat; remove the route before its last grant'); END;

CREATE TABLE telegram_bindings (
  bot_id        TEXT NOT NULL,
  chat_id       TEXT NOT NULL,
  topic_id      INTEGER NOT NULL DEFAULT 0 CHECK (topic_id >= 0),
  label         TEXT NOT NULL DEFAULT '' CHECK (length(label) <= 64),
  repo_key      TEXT CHECK (repo_key IS NULL OR (length(repo_key) BETWEEN 3 AND 200 AND repo_key = lower(repo_key))),
  cwd           TEXT CHECK (cwd IS NULL OR (substr(cwd, 1, 1) = '/' AND length(cwd) <= 1024
                  AND instr(cwd, '/../') = 0 AND instr(cwd, '/./') = 0 AND instr(cwd, '//') = 0
                  AND cwd NOT GLOB '*/..' AND cwd NOT GLOB '*/.')),
  vault         TEXT CHECK (vault IS NULL OR length(vault) <= 1024),
  profile       TEXT CHECK (profile IS NULL OR profile IN ('front-desk','chief-inbox','clip')),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  PRIMARY KEY (bot_id, chat_id, topic_id),
  FOREIGN KEY (bot_id, chat_id) REFERENCES telegram_chats(bot_id, chat_id) ON DELETE CASCADE,
  CHECK (topic_id = 0 OR substr(chat_id, 1, 1) = '-')
) STRICT;
CREATE TRIGGER telegram_bindings_topic_forum_ins BEFORE INSERT ON telegram_bindings
  WHEN NEW.topic_id <> 0 AND NOT EXISTS (SELECT 1 FROM telegram_chats c WHERE c.bot_id = NEW.bot_id AND c.chat_id = NEW.chat_id AND c.is_forum = 1)
  BEGIN SELECT RAISE(ABORT, 'a topic binding needs a forum chat'); END;
CREATE TRIGGER telegram_bindings_topic_forum_upd BEFORE UPDATE ON telegram_bindings
  WHEN NEW.topic_id <> 0 AND NOT EXISTS (SELECT 1 FROM telegram_chats c WHERE c.bot_id = NEW.bot_id AND c.chat_id = NEW.chat_id AND c.is_forum = 1)
  BEGIN SELECT RAISE(ABORT, 'a topic binding needs a forum chat'); END;
CREATE TRIGGER telegram_chats_forum_bound_upd BEFORE UPDATE OF is_forum ON telegram_chats
  WHEN NEW.is_forum = 0 AND EXISTS (SELECT 1 FROM telegram_bindings b WHERE b.bot_id = NEW.bot_id AND b.chat_id = NEW.chat_id AND b.topic_id <> 0)
  BEGIN SELECT RAISE(ABORT, 'topic bindings exist; remove them before clearing is_forum'); END;

CREATE TABLE notification_routes (
  route_id      INTEGER PRIMARY KEY,
  event_class   TEXT NOT NULL CHECK (event_class IN ('decision_needed','pr_blocked','pr_ready','quota_alert','station_health')),
  scope_repo    TEXT NOT NULL DEFAULT '*' CHECK (length(scope_repo) BETWEEN 1 AND 200 AND scope_repo = lower(scope_repo)),
  sink          TEXT NOT NULL CHECK (sink IN ('t3','telegram','both')),
  bot_id        TEXT,
  chat_id       TEXT,
  topic_id      INTEGER NOT NULL DEFAULT 0 CHECK (topic_id >= 0),
  t3_thread     TEXT CHECK (t3_thread IS NULL OR length(t3_thread) BETWEEN 1 AND 200),
  enabled       INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0,1)),
  event_id      INTEGER NOT NULL REFERENCES events(id),
  FOREIGN KEY (bot_id, chat_id) REFERENCES telegram_chats(bot_id, chat_id) ON DELETE RESTRICT,
  CHECK ((sink = 't3') = (bot_id IS NULL AND chat_id IS NULL)),
  CHECK ((bot_id IS NULL) = (chat_id IS NULL)),
  CHECK (sink <> 'telegram' OR t3_thread IS NULL),
  CHECK (sink <> 't3' OR topic_id = 0),
  CHECK (topic_id = 0 OR substr(chat_id, 1, 1) = '-')
) STRICT;
CREATE UNIQUE INDEX notification_routes_uq ON notification_routes
  (event_class, scope_repo, COALESCE(bot_id, ''), COALESCE(chat_id, ''), topic_id, COALESCE(t3_thread, ''));
CREATE TRIGGER notification_routes_granted_ins BEFORE INSERT ON notification_routes
  WHEN NEW.chat_id IS NOT NULL AND NEW.chat_id IS NOT (SELECT user_id FROM telegram_operator)
   AND NOT EXISTS (SELECT 1 FROM telegram_grants g WHERE g.bot_id = NEW.bot_id AND g.chat_id = NEW.chat_id)
  BEGIN SELECT RAISE(ABORT, 'a Telegram destination must hold a grant on that bot'); END;
CREATE TRIGGER notification_routes_granted_upd BEFORE UPDATE ON notification_routes
  WHEN NEW.chat_id IS NOT NULL AND NEW.chat_id IS NOT (SELECT user_id FROM telegram_operator)
   AND NOT EXISTS (SELECT 1 FROM telegram_grants g WHERE g.bot_id = NEW.bot_id AND g.chat_id = NEW.chat_id)
  BEGIN SELECT RAISE(ABORT, 'a Telegram destination must hold a grant on that bot'); END;
CREATE TRIGGER notification_routes_enabled_ins BEFORE INSERT ON notification_routes
  WHEN NEW.enabled = 1 AND NEW.chat_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM telegram_chats c JOIN telegram_bots b ON b.bot_id = c.bot_id
       WHERE c.bot_id = NEW.bot_id AND c.chat_id = NEW.chat_id AND c.enabled = 1 AND b.enabled = 1)
  BEGIN SELECT RAISE(ABORT, 'an enabled route needs an enabled chat on an enabled bot'); END;
CREATE TRIGGER notification_routes_enabled_upd BEFORE UPDATE ON notification_routes
  WHEN NEW.enabled = 1 AND NEW.chat_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM telegram_chats c JOIN telegram_bots b ON b.bot_id = c.bot_id
       WHERE c.bot_id = NEW.bot_id AND c.chat_id = NEW.chat_id AND c.enabled = 1 AND b.enabled = 1)
  BEGIN SELECT RAISE(ABORT, 'an enabled route needs an enabled chat on an enabled bot'); END;
CREATE TRIGGER telegram_chats_routed_disable BEFORE UPDATE OF enabled ON telegram_chats
  WHEN NEW.enabled = 0 AND EXISTS (SELECT 1 FROM notification_routes r WHERE r.bot_id = NEW.bot_id AND r.chat_id = NEW.chat_id AND r.enabled = 1)
  BEGIN SELECT RAISE(ABORT, 'an enabled route names this chat'); END;
CREATE TRIGGER telegram_bots_routed_disable BEFORE UPDATE OF enabled ON telegram_bots
  WHEN NEW.enabled = 0 AND EXISTS (SELECT 1 FROM notification_routes r WHERE r.bot_id = NEW.bot_id AND r.enabled = 1)
  BEGIN SELECT RAISE(ABORT, 'an enabled route names this bot'); END;
CREATE TRIGGER telegram_chats_operator_enabled_ins BEFORE INSERT ON telegram_chats
  WHEN NEW.enabled = 0 AND NEW.chat_id IS (SELECT user_id FROM telegram_operator)
  BEGIN SELECT RAISE(ABORT, 'the operator chat is never disabled'); END;
CREATE TRIGGER telegram_chats_operator_enabled_upd BEFORE UPDATE OF enabled ON telegram_chats
  WHEN NEW.enabled = 0 AND NEW.chat_id IS (SELECT user_id FROM telegram_operator)
  BEGIN SELECT RAISE(ABORT, 'the operator chat is never disabled'); END;
CREATE TRIGGER telegram_operator_chat_enabled_ins BEFORE INSERT ON telegram_operator
  WHEN EXISTS (SELECT 1 FROM telegram_chats c WHERE c.chat_id = NEW.user_id AND c.enabled = 0)
  BEGIN SELECT RAISE(ABORT, 'the new operator chat is disabled; enable it first'); END;
CREATE TRIGGER telegram_operator_chat_enabled_upd BEFORE UPDATE ON telegram_operator
  WHEN EXISTS (SELECT 1 FROM telegram_chats c WHERE c.chat_id = NEW.user_id AND c.enabled = 0)
  BEGIN SELECT RAISE(ABORT, 'the new operator chat is disabled; enable it first'); END;
CREATE TRIGGER telegram_operator_rotation_ins BEFORE INSERT ON telegram_operator
  WHEN EXISTS (SELECT 1 FROM telegram_grants g WHERE g.subject = 'user:' || NEW.user_id)
    OR EXISTS (SELECT 1 FROM notification_routes r WHERE r.chat_id IS NOT NULL AND r.chat_id IS NOT NEW.user_id
               AND NOT EXISTS (SELECT 1 FROM telegram_grants g WHERE g.bot_id = r.bot_id AND g.chat_id = r.chat_id))
  BEGIN SELECT RAISE(ABORT, 'the operator change leaves a grantee operator or an ungranted route'); END;
CREATE TRIGGER telegram_operator_rotation_upd BEFORE UPDATE ON telegram_operator
  WHEN EXISTS (SELECT 1 FROM telegram_grants g WHERE g.subject = 'user:' || NEW.user_id)
    OR EXISTS (SELECT 1 FROM notification_routes r WHERE r.chat_id IS NOT NULL AND r.chat_id IS NOT NEW.user_id
               AND NOT EXISTS (SELECT 1 FROM telegram_grants g WHERE g.bot_id = r.bot_id AND g.chat_id = r.chat_id))
  BEGIN SELECT RAISE(ABORT, 'the operator change leaves a grantee operator or an ungranted route'); END;

CREATE TABLE telegram_projection (
  seq           INTEGER PRIMARY KEY CHECK (seq >= 1),
  doc           TEXT NOT NULL,
  doc_sha256    TEXT NOT NULL CHECK (length(doc_sha256) = 64),
  sig           TEXT NOT NULL,
  key_id        TEXT NOT NULL CHECK (length(key_id) = 16),
  event_id      INTEGER NOT NULL REFERENCES events(id)
) STRICT;
CREATE TRIGGER telegram_projection_next_seq BEFORE INSERT ON telegram_projection
  WHEN NEW.seq IS NOT (SELECT COALESCE(MAX(seq), 0) + 1 FROM telegram_projection)
  BEGIN SELECT RAISE(ABORT, 'telegram_projection seq must be last + 1'); END;
CREATE TRIGGER telegram_projection_no_update BEFORE UPDATE ON telegram_projection
  BEGIN SELECT RAISE(ABORT, 'telegram_projection is append-only'); END;
CREATE TRIGGER telegram_projection_no_delete BEFORE DELETE ON telegram_projection
  BEGIN SELECT RAISE(ABORT, 'telegram_projection is append-only'); END;
