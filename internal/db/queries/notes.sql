-- The notes belong to the install (one database per household): everyone who may use the app
-- sees and changes the same ones. owner is who wrote a note, for that person's export and
-- deletion of their own data.

-- name: ListNotes :many
SELECT * FROM notes
ORDER BY created_at DESC
LIMIT 500;

-- name: CreateNote :one
INSERT INTO notes (owner, title, body)
VALUES (@owner, @title, @body)
RETURNING *;

-- name: UpdateNote :one
UPDATE notes
SET title = $2, body = $3, updated_at = now()
WHERE id = $1
RETURNING *;

-- name: DeleteNote :execrows
DELETE FROM notes WHERE id = $1;

-- name: ListNotesByOwner :many
-- One person's notes, for their export.
SELECT * FROM notes
WHERE owner = $1
ORDER BY created_at
LIMIT 10001;

-- name: DeleteNotesByOwner :many
-- One person's notes, deleted at their request.
DELETE FROM notes WHERE owner = $1 RETURNING id;
