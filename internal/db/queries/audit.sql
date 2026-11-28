-- name: InsertAudit :exec
INSERT INTO audit_log (caller, auth_kind, action, target_id, detail)
VALUES (@caller, @auth_kind, @action, @target_id, sqlc.narg('detail'));
