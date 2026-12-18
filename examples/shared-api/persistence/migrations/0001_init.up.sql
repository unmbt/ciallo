CREATE TABLE "todos" (
  "id" BIGSERIAL PRIMARY KEY,
  "slug" TEXT NOT NULL,
  "title" TEXT NOT NULL,
  "done" BOOLEAN NOT NULL,
  CONSTRAINT "uq_todos_slug" UNIQUE ("slug")
);