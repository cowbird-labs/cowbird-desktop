// Command seed populates a throwaway Vault with a demo identity and a
// representative set of items, labels, and favorites, so the screenshot
// script (scripts/screenshots/generate.sh) has realistic data to show.
//
// It is a development tool, not part of the application: it drives the same
// internal packages the GUI uses (vault, core, sharing, organization), so the
// seeded data is exactly what the app would have written itself.
package main

import (
	"context"
	"flag"
	"fmt"
	"log"

	"cowbird/internal/auth"
	"cowbird/internal/config"
	"cowbird/internal/core"
	"cowbird/internal/credentials"
	"cowbird/internal/items"
	"cowbird/internal/organization"
	"cowbird/internal/vault"
)

// memStore satisfies credentials.CredentialStore without touching the OS
// keyring — the seeder authenticates once and exits, so nothing persists.
type memStore map[string]string

func (m memStore) Get(key string) (string, error) {
	v, ok := m[key]
	if !ok {
		return "", fmt.Errorf("credential %q not set", key)
	}
	return v, nil
}
func (m memStore) Set(key, value string) error { m[key] = value; return nil }
func (m memStore) Delete(key string) error     { delete(m, key); return nil }

var _ credentials.CredentialStore = memStore{}

func main() {
	addr := flag.String("addr", "http://127.0.0.1:8210", "Vault address")
	mount := flag.String("mount", "cowbird", "KV v2 mount path")
	user := flag.String("user", "demo", "userpass username")
	pass := flag.String("pass", "demopass", "userpass password")
	unlock := flag.String("unlock", "correct-horse-battery", "unlock password for the identity")
	shareTo := flag.String("share-to", "", "entity ID to share the reddit item with (optional)")
	flag.Parse()

	ctx := context.Background()

	store := memStore{"username": *user, "password": *pass}
	v, err := vault.NewVault(config.Vault{Address: *addr, MountPath: *mount}, store, &auth.Userpass{})
	if err != nil {
		log.Fatalf("connecting to vault: %v", err)
	}

	// First run creates and publishes the identity; a rerun unlocks the
	// existing one, so the seeder is safe to run twice against the same Vault
	// (items will duplicate, though — it assumes a fresh dev server).
	id, err := core.InitIdentity(ctx, v, []byte(*unlock))
	if err != nil {
		log.Fatalf("initialising identity: %v", err)
	}
	app := core.NewApp(v, id)

	contents := []items.Content{
		items.Login{
			Title:    "reddit",
			Username: "demo",
			Password: "hunter2-not-really",
			URLs:     []string{"reddit.com"},
			TOTP:     "JBSWY3DPEHPK3PXP",
		},
		items.Login{
			Title:    "GitHub",
			Username: "octocat",
			Password: "correct-battery-staple",
			URLs:     []string{"github.com", "gist.github.com"},
			TOTP:     "JBSWY3DPEHPK3PXP",
			Note:     "Work account. Recovery codes are in the safe.",
		},
		items.Login{
			Title:    "Proton Mail",
			Username: "demo@proton.me",
			Password: "another-fine-password",
			URLs:     []string{"account.proton.me"},
		},
		items.Card{
			Title:          "Visa Platinum",
			Cardholder:     "A DEMO CARDHOLDER",
			Number:         "4242424242424242",
			ExpirationDate: "08/28",
			CVV:            "123",
			PIN:            "1234",
		},
		items.Note{
			Title: "Home network",
			Body:  "Router: 192.168.1.1\nSSID: BirdNest (guest: BirdNest-Guest)\nISP account number: 555-0100-42",
		},
		items.Identity{
			Title:     "Personal identity",
			FirstName: "Avery",
			LastName:  "Demo",
			Email:     "avery@example.net",
			Phone:     "+1 555 0100",
			Address:   "1 Example Way\nSpringfield",
			Company:   "Example Labs",
			JobTitle:  "Ornithologist",
		},
		items.Password{
			Title:    "NAS admin",
			Password: "swordfish-but-longer",
			Note:     "Web UI on nas.local:5000.",
		},
		items.Custom{
			Title: "Storage unit",
			CustomFields: []items.Field{
				{Type: items.FieldText, Label: "Unit number", Value: "B-217"},
				{Type: items.FieldHidden, Label: "Gate code", Value: "4711#"},
				{Type: items.FieldURL, Label: "Booking page", Value: "storage.example.com"},
			},
		},
	}

	ids := make(map[string]string, len(contents)) // title → item ID
	for _, c := range contents {
		env, err := app.Service.CreateItem(ctx, c)
		if err != nil {
			log.Fatalf("creating item: %v", err)
		}
		title := titleOf(c)
		ids[title] = env.ID
		fmt.Printf("created %-18s %s\n", title, env.ID)
	}

	// Organization overlay: labels with colors, assignments, and favorites.
	// Only reddit is favorited so it deterministically sorts to row 0, which
	// the screenshot script clicks by position.
	org := organization.New()
	social, _ := org.AddLabel("social", "#7d110c")
	work, _ := org.AddLabel("work", "#1c64b8")
	finance, _ := org.AddLabel("finance", "#2e7d32")
	org.AssignLabel(ids["reddit"], social.ID)
	org.AssignLabel(ids["GitHub"], work.ID)
	org.AssignLabel(ids["Proton Mail"], work.ID)
	org.AssignLabel(ids["NAS admin"], work.ID)
	org.AssignLabel(ids["Visa Platinum"], finance.ID)
	org.SetFavorite(ids["reddit"], true)
	if err := app.SaveOrganization(ctx, org); err != nil {
		log.Fatalf("saving organization: %v", err)
	}

	if *shareTo != "" {
		if err := app.Service.Share(ctx, ids["reddit"], *shareTo); err != nil {
			log.Fatalf("sharing reddit with %s: %v", *shareTo, err)
		}
		fmt.Printf("shared reddit with %s\n", *shareTo)
	}

	fmt.Printf("seeded %d items for entity %s\n", len(contents), v.EntityID)
}

// titleOf mirrors the UI's rule that the title is always the first field.
func titleOf(c items.Content) string {
	switch t := c.(type) {
	case items.Login:
		return t.Title
	case items.Card:
		return t.Title
	case items.Note:
		return t.Title
	case items.Identity:
		return t.Title
	case items.Password:
		return t.Title
	case items.Custom:
		return t.Title
	}
	return ""
}
