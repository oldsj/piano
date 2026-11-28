//go:build optdeps

package optdeps

import (
	_ "github.com/coreos/go-oidc/v3/oidc"          // the oidc option: internal/oidc
	_ "github.com/modelcontextprotocol/go-sdk/mcp" // the mcp option: internal/server/mcp.go
	_ "golang.org/x/oauth2"                        // the oidc option: internal/oidc
	_ "gonum.org/v1/gonum/stat"                    // the stats option: internal/stats
)
