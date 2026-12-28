package main

import (
	"context"
	"encoding/base64"
	"fmt"
	"log"
	"net/http"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/sagernet/asc-go/asc"
)

const (
	appID             = "6838384156"
	groupID           = "e4310d75-7ea7-4764-bc21-8cf30f64999b"
	buildPollInterval = 15 * time.Second
)

func createASCClient(expireDuration time.Duration) *asc.Client {
	var (
		privateKey []byte
		err        error
	)
	if keyPath := os.Getenv("ASC_KEY_PATH"); keyPath != "" {
		privateKey, err = os.ReadFile(keyPath)
	} else {
		privateKey, err = base64.StdEncoding.DecodeString(strings.TrimSpace(os.Getenv("ASC_KEY")))
	}
	if err != nil {
		log.Fatal("load the App Store Connect private key: ", err)
	}
	tokenConfig, err := asc.NewTokenConfig(os.Getenv("ASC_KEY_ID"), "", expireDuration, privateKey)
	if err != nil {
		log.Fatal("asc.NewTokenConfig: ", err)
	}
	return asc.NewClient(tokenConfig.Client())
}

func printNextProjectVersion(ctx context.Context, marketingVersion string) {
	builds, _, err := createASCClient(time.Minute).Builds.ListBuilds(ctx, &asc.ListBuildsQuery{
		FilterApp:                       []string{appID},
		FilterPreReleaseVersionPlatform: []string{string(asc.PlatformIOS)},
		FilterPreReleaseVersionVersion:  []string{marketingVersion},
		Limit:                           200,
	})
	if err != nil {
		log.Fatalf("App Store Connect: list builds for %s: %v", marketingVersion, err)
	}
	nextProjectVersion := 1
	for _, build := range builds.Data {
		projectVersion, err := strconv.Atoi(*build.Attributes.Version)
		if err != nil {
			log.Fatal("parse build number: ", err)
		}
		nextProjectVersion = max(nextProjectVersion, projectVersion+1)
	}
	fmt.Println(nextProjectVersion)
}

func publishTestflight(ctx context.Context, marketingVersion string, projectVersion string, releaseNotes string) {
	if releaseNotes == "" {
		releaseNotes = fmt.Sprintf("Swipterm %s (%s)", marketingVersion, projectVersion)
	}
	client := createASCClient(20 * time.Minute)
	query := &asc.ListBuildsQuery{
		FilterApp:                       []string{appID},
		FilterPreReleaseVersionPlatform: []string{string(asc.PlatformIOS)},
		FilterPreReleaseVersionVersion:  []string{marketingVersion},
		FilterVersion:                   []string{projectVersion},
		Limit:                           1,
	}
	name := fmt.Sprintf("%s (%s)", marketingVersion, projectVersion)
	for {
		builds, _, err := client.Builds.ListBuilds(ctx, query)
		if err != nil {
			log.Fatalf("App Store Connect: look up build %s: %v", name, err)
		}
		if len(builds.Data) == 0 {
			log.Print(name, " waiting for build upload")
			select {
			case <-ctx.Done():
				log.Fatalf("TestFlight: waiting for upload of %s: %v", name, ctx.Err())
			case <-time.After(buildPollInterval):
			}
			continue
		}
		build := builds.Data[0]
		state := *build.Attributes.ProcessingState
		if state == "PROCESSING" {
			log.Print(name, " waiting for process: ", state)
			select {
			case <-ctx.Done():
				log.Fatalf("TestFlight: waiting for processing of %s: %v", name, ctx.Err())
			case <-time.After(buildPollInterval):
			}
			continue
		}
		if state != "VALID" {
			log.Fatalf("%s processing state: %s", name, state)
		}
		localizations, _, err := client.TestFlight.ListBetaBuildLocalizationsForBuild(ctx, build.ID, nil)
		if err != nil {
			log.Fatalf("TestFlight: list localizations for %s: %v", name, err)
		}
		index := slices.IndexFunc(localizations.Data, func(localization asc.BetaBuildLocalization) bool {
			return *localization.Attributes.Locale == "en-US"
		})
		if index < 0 {
			log.Fatal(name, " has no en-US localization")
		}
		localization := localizations.Data[index]
		if localization.Attributes.WhatsNew == nil || *localization.Attributes.WhatsNew == "" {
			log.Print(name, " update localization")
			_, _, err = client.TestFlight.UpdateBetaBuildLocalization(ctx, localization.ID, &releaseNotes)
			if err != nil {
				log.Fatalf("TestFlight: update en-US release notes for %s: %v", name, err)
			}
		}
		log.Print(name, " publish")
		response, err := client.TestFlight.AddBuildsToBetaGroup(ctx, groupID, []string{build.ID})
		if response != nil && (response.StatusCode == http.StatusUnprocessableEntity || response.StatusCode == http.StatusNotFound) {
			message := fmt.Sprintf("TestFlight: waiting to add %s to beta group %s (HTTP %d)", name, groupID, response.StatusCode)
			if err != nil {
				message += ": " + err.Error()
			}
			log.Print(message)
			select {
			case <-ctx.Done():
				log.Fatalf("TestFlight: waiting to add %s to beta group %s: %v", name, groupID, ctx.Err())
			case <-time.After(buildPollInterval):
			}
			continue
		}
		if err != nil {
			log.Fatalf("TestFlight: add %s to beta group %s: %v", name, groupID, err)
		}
		detail, _, err := client.TestFlight.GetBuildBetaDetailForBuild(ctx, build.ID, nil)
		if err != nil {
			log.Fatalf("TestFlight: get beta details for %s: %v", name, err)
		}
		if detail.Data.Attributes != nil && detail.Data.Attributes.ExternalBuildState != nil &&
			(*detail.Data.Attributes.ExternalBuildState == asc.ExternalBetaStateInTesting ||
				*detail.Data.Attributes.ExternalBuildState == asc.ExternalBetaStateApproved) {
			return
		}
		submissions, _, err := client.TestFlight.ListBetaAppReviewSubmissions(ctx, &asc.ListBetaAppReviewSubmissionsQuery{
			FilterBuild: []string{build.ID},
		})
		if err != nil {
			log.Fatalf("TestFlight: list beta review submissions for %s: %v", name, err)
		}
		if len(submissions.Data) == 0 {
			log.Print(name, " create submission")
			_, _, err = client.TestFlight.CreateBetaAppReviewSubmission(ctx, build.ID)
			if err != nil {
				if strings.Contains(err.Error(), "ANOTHER_BUILD_IN_REVIEW") {
					log.Printf("TestFlight: submit %s for beta review: %v", name, err)
					return
				}
				log.Fatalf("TestFlight: submit %s for beta review: %v", name, err)
			}
		}
		return
	}
}
