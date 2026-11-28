package audit

import (
	"slices"
	"strings"
	"testing"
)

// The oidc option's part of the chart's policy.

var oidcSetup = []string{"auth.mode=oidc", "auth.oidc.clientID=app", "auth.oidc.existingSecret=app-oidc",
	"auth.allowedSubjects={user-1}", "auth.oidc.to[0].ipBlock.cidr=203.0.113.10/32"}

// The chart refuses an identity provider setup that is missing a part: no client, no Secret,
// nobody allowed in, or no egress peers and ports (an egress rule without peers would allow
// every address).
func TestChartRefusesUnsafeOIDC(t *testing.T) {
	if docs := render(t, base(oidcSetup...)...); len(policy(docs)) != 0 {
		t.Errorf("a complete oidc setup breaks the policy: %v", policy(docs))
	}
	for label, set := range map[string][]string{
		"without a client":     without(oidcSetup, "auth.oidc.clientID"),
		"without its Secret":   without(oidcSetup, "auth.oidc.existingSecret"),
		"with nobody allowed":  without(oidcSetup, "auth.allowedSubjects"),
		"without egress peers": without(oidcSetup, "auth.oidc.to"),
		"without ports":        append(slices.Clone(oidcSetup), "auth.oidc.ports=null"),
	} {
		if _, err := helmTemplate(t, base(set...)...); err == nil || !strings.Contains(err.Error(), "auth.mode") {
			t.Errorf("oidc %s: got %v, want a refusal", label, err)
		}
	}
}

// In oidc mode the server's egress opens to the provider's peers on its ports and nothing else
// is added; in the other modes there is no such rule.
func TestChartOIDCEgressIsOnlyTheProvider(t *testing.T) {
	egress := func(set ...string) []any {
		np := find(render(t, base(set...)...), "NetworkPolicy", "app")
		if np == nil {
			t.Fatal("the server's NetworkPolicy is missing")
		}
		return asList(at(np, "spec", "egress"))
	}
	none := egress()
	oidc := egress(append(slices.Clone(oidcSetup), "auth.oidc.ports={8443}")...)
	if len(oidc) != len(none)+1 {
		t.Fatalf("oidc mode has %d egress rules, the others %d: want exactly one more", len(oidc), len(none))
	}
	rule := oidc[len(oidc)-1]
	if at(asList(at(rule, "to"))[0], "ipBlock", "cidr") != "203.0.113.10/32" || at(asList(at(rule, "ports"))[0], "port") != 8443 {
		t.Errorf("the provider's egress rule is %v", rule)
	}
}
