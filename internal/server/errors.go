package server

import "app/internal/api"

func apiError(code, message string) api.Error {
	return api.Error{Error: api.ErrorDetail{Code: code, Message: message}}
}

var errNotFound = apiError("not_found", "Not found.")
