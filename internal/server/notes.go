package server

import (
	"context"
	"errors"

	"app/internal/api"
	"app/internal/auth"
	"app/internal/db/dbq"
	"app/internal/writes"
)

func toNote(n dbq.Note) api.Note {
	return api.Note{Id: n.ID, Owner: n.Owner, Title: n.Title, Body: n.Body, CreatedAt: n.CreatedAt, UpdatedAt: n.UpdatedAt}
}

// caller is who a write is recorded as. The contract's security has already required a caller
// who may write before a handler runs.
func caller(ctx context.Context) writes.Caller {
	id, _ := auth.From(ctx)
	return writes.Caller{Name: id.Name, Kind: id.Kind, Owner: id.Owner()}
}

// ListNotes lists the notes.
func (s *Server) ListNotes(ctx context.Context, _ api.ListNotesRequestObject) (api.ListNotesResponseObject, error) {
	rows, err := s.read.ListNotes(ctx)
	if err != nil {
		return nil, err
	}
	items := make([]api.Note, len(rows))
	for i, n := range rows {
		items[i] = toNote(n)
	}
	return api.ListNotes200JSONResponse{Items: items}, nil
}

// CreateNote adds a note.
func (s *Server) CreateNote(ctx context.Context, req api.CreateNoteRequestObject) (api.CreateNoteResponseObject, error) {
	n, err := s.writes.CreateNote(ctx, caller(ctx), req.Body.Title, req.Body.Body)
	if err != nil {
		return nil, err
	}
	return api.CreateNote201JSONResponse(toNote(n)), nil
}

// UpdateNote replaces a note's title and body.
func (s *Server) UpdateNote(ctx context.Context, req api.UpdateNoteRequestObject) (api.UpdateNoteResponseObject, error) {
	n, err := s.writes.UpdateNote(ctx, caller(ctx), req.NoteId, req.Body.Title, req.Body.Body)
	if errors.Is(err, writes.ErrNotFound) {
		return api.UpdateNote404JSONResponse{NotFoundJSONResponse: api.NotFoundJSONResponse(errNotFound)}, nil
	}
	if err != nil {
		return nil, err
	}
	return api.UpdateNote200JSONResponse(toNote(n)), nil
}

// DeleteNote deletes a note.
func (s *Server) DeleteNote(ctx context.Context, req api.DeleteNoteRequestObject) (api.DeleteNoteResponseObject, error) {
	err := s.writes.DeleteNote(ctx, caller(ctx), req.NoteId)
	if errors.Is(err, writes.ErrNotFound) {
		return api.DeleteNote404JSONResponse{NotFoundJSONResponse: api.NotFoundJSONResponse(errNotFound)}, nil
	}
	if err != nil {
		return nil, err
	}
	return api.DeleteNote204Response{}, nil
}
