package server

import (
	"context"
	"strings"
	"time"

	"app/internal/api"
	"app/internal/auth"
)

// GetMe says who is calling, and where a browser signs in when nobody is.
func (s *Server) GetMe(ctx context.Context, _ api.GetMeRequestObject) (api.GetMeResponseObject, error) {
	id, ok := auth.From(ctx)
	if !ok {
		me := api.GetMe200JSONResponse{}
		if p := s.auth.LoginPath(); p != "" {
			me.LoginPath = &p
		}
		return me, nil
	}
	name := id.Name
	if id.Kind == "session" {
		// Stored as "sub:<subject>" or "email:<address>"; people read the part after the colon.
		_, name, _ = strings.Cut(name, ":")
	}
	kind := api.MeKind(id.Kind)
	return api.GetMe200JSONResponse{SignedIn: true, Name: &name, Kind: &kind, Write: id.Write}, nil
}

// Logout ends the browser session, if there is one, and clears the cookie.
func (s *Server) Logout(ctx context.Context, _ api.LogoutRequestObject) (api.LogoutResponseObject, error) {
	cleared, err := s.auth.Logout(ctx)
	if err != nil {
		return nil, err
	}
	return api.Logout204Response{Headers: api.Logout204ResponseHeaders{SetCookie: &cleared}}, nil
}

// exportLimit is how many notes one export holds.
const exportLimit = 10000

// ExportMyData returns everything the caller wrote.
func (s *Server) ExportMyData(ctx context.Context, _ api.ExportMyDataRequestObject) (api.ExportMyDataResponseObject, error) {
	id, _ := auth.From(ctx)
	rows, err := s.read.ListNotesByOwner(ctx, id.Owner())
	if err != nil {
		return nil, err
	}
	out := api.ExportMyData200JSONResponse{Person: id.Owner(), ExportedAt: time.Now().UTC(), Truncated: len(rows) > exportLimit}
	rows = rows[:min(len(rows), exportLimit)]
	out.Notes = make([]api.Note, len(rows))
	for i, n := range rows {
		out.Notes[i] = toNote(n)
	}
	return out, nil
}

// DeleteMyData deletes everything the caller wrote and ends their sessions.
func (s *Server) DeleteMyData(ctx context.Context, _ api.DeleteMyDataRequestObject) (api.DeleteMyDataResponseObject, error) {
	who := caller(ctx)
	n, err := s.writes.DeletePersonData(ctx, who, who.Owner)
	if err != nil {
		return nil, err
	}
	return api.DeleteMyData200JSONResponse{Notes: n}, nil
}
