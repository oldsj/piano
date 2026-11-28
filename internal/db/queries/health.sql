-- name: Ping :one
SELECT 1::int;

-- name: ServerVersionNum :one
SELECT current_setting('server_version_num')::int;
