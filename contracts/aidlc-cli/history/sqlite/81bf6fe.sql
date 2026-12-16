-- Synthetic data using the schema before native_question_receipts, from revision 81bf6fe.
CREATE TABLE chats (id TEXT PRIMARY KEY, agent TEXT NOT NULL, title TEXT NOT NULL, modified REAL NOT NULL, transcript BLOB NOT NULL);
CREATE TABLE projects (id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE);
CREATE TABLE chat_titles (id TEXT PRIMARY KEY, title TEXT NOT NULL, origin TEXT NOT NULL);
CREATE TABLE conversation_drafts (id TEXT PRIMARY KEY, draft BLOB NOT NULL);
CREATE TABLE composer_outbox (id TEXT PRIMARY KEY, conversation TEXT NOT NULL, payload TEXT NOT NULL, state TEXT NOT NULL);
INSERT INTO projects VALUES ('10000000-0000-0000-0000-000000000000', '/synthetic/Projeto histórico');
INSERT INTO chats VALUES (
  '20000000-0000-0000-0000-000000000000', 'codex', 'Pergunta histórica', 0,
  CAST('{"messages":[{"id":"30000000-0000-0000-0000-000000000000","role":"user","text":"Pergunta histórica"},{"id":"40000000-0000-0000-0000-000000000000","role":"agent","text":"Resposta histórica"}],"activities":[]}' AS BLOB)
);
INSERT INTO chats VALUES (
  '50000000-0000-0000-0000-000000000000', 'claude', 'Outro agente', 0,
  CAST('{"messages":[],"activities":[]}' AS BLOB)
);
INSERT INTO chats VALUES ('60000000-0000-0000-0000-000000000000','codex','Dados corrompidos',0,CAST('{' AS BLOB));
INSERT INTO chat_titles VALUES ('20000000-0000-0000-0000-000000000000', 'Título histórico', 'manual');
INSERT INTO conversation_drafts VALUES ('20000000-0000-0000-0000-000000000000', CAST('Rascunho histórico' AS BLOB));
INSERT INTO composer_outbox VALUES (
  '70000000-0000-0000-0000-000000000000','20000000-0000-0000-0000-000000000000',
  '{"id":"70000000-0000-0000-0000-000000000000","draft":"Ação histórica","details":{"images":[],"references":[],"skills":[]},"state":"waiting","options":{}}', 'waiting'
);
