package task_test

import (
	"encoding/json"
	"os"
	"slices"
	"testing"

	"github.com/craig-hunt/go-standards/internal/task"
)

// The image smoke test reads its expected seed titles from this fixture, so
// this test keeps the fixture and the seeded data from drifting apart.
const (
	seedTitlesFixture = "testdata/seed-titles.json"
	msgReadFixture    = "read %s: %v"
	msgParseFixture   = "parse %s: %v"
	msgFixtureDrifted = "%s holds %q, but SeedTitles holds %q"
)

func TestSeedTitlesFixtureMatchesSeedTitles(t *testing.T) {
	raw, err := os.ReadFile(seedTitlesFixture)
	if err != nil {
		t.Fatalf(msgReadFixture, seedTitlesFixture, err)
	}
	var fixture []task.Title
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf(msgParseFixture, seedTitlesFixture, err)
	}
	if !slices.Equal(fixture, task.SeedTitles) {
		t.Fatalf(msgFixtureDrifted, seedTitlesFixture, fixture, task.SeedTitles)
	}
}
