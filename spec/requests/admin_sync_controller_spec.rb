# frozen_string_literal: true

RSpec.describe DiscourseDatasets::AdminSyncController do
  fab!(:admin)
  fab!(:moderator)
  fab!(:category)

  before { configure_dataset_plugin(category) }

  describe "#show" do
    it "is only for admins" do
      sign_in(moderator)
      get "/admin/datasets/sync.json"

      expect(response.status).to eq(404)
    end

    it "returns the current run, local counts and setup" do
      sign_in(admin)
      sync_run =
        DiscourseDatasets::SyncRun.create!(
          user: admin,
          status: :completed,
          catalog: {
            "package_sha256" => "pkg-1",
          },
          completed_at: 1.hour.ago,
        )
      DiscourseDatasets::Dataset.create!(slug: "mnist", topic_id: Fabricate(:topic).id)

      get "/admin/datasets/sync.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["sync_run"]).to include(
        "id" => sync_run.id,
        "status" => "completed",
      )
      expect(response.parsed_body["local"]).to include(
        "datasets" => 1,
        "topics" => 1,
        "outdated" => 0,
      )
      expect(response.parsed_body["setup"]).to include("api_key" => true, "auto_sync" => false)
    end
  end

  describe "#create" do
    before { sign_in(admin) }

    it "starts a sync in the requested mode" do
      expect_enqueued_with(job: Jobs::DiscourseDatasets::SyncCatalog) do
        post "/admin/datasets/sync.json", params: { mode: "full" }
      end

      expect(response.status).to eq(201)
      expect(DiscourseDatasets::SyncRun.current).to have_attributes(mode: "full", status: "pending")
    end

    it "refuses to start a second sync while one runs" do
      DiscourseDatasets::SyncRun.create!(
        user: admin,
        status: :processing,
        checkpoint: {
          "heartbeat" => Time.current.to_i,
        },
      )

      post "/admin/datasets/sync.json"

      expect(response.status).to eq(422)
      expect(DiscourseDatasets::SyncRun.count).to eq(1)
    end

    it "explains what is missing when the API key is not set" do
      SiteSetting.discourse_datasets_api_key = ""

      post "/admin/datasets/sync.json"

      expect(response.status).to eq(422)
      expect(response.parsed_body["errors"].first).to eq(
        I18n.t("discourse_datasets.errors.missing_api_key"),
      )
    end
  end

  describe "#pause and #resume" do
    before { sign_in(admin) }

    it "pauses a running sync and resumes it" do
      sync_run =
        DiscourseDatasets::SyncRun.create!(
          user: admin,
          status: :processing,
          checkpoint: {
            "heartbeat" => Time.current.to_i,
          },
        )

      post "/admin/datasets/sync/pause.json"
      expect(response.status).to eq(204)
      expect(sync_run.reload).to be_paused

      expect_enqueued_with(
        job: Jobs::DiscourseDatasets::SyncCatalog,
        args: {
          sync_run_id: sync_run.id,
        },
      ) { post "/admin/datasets/sync/resume.json" }
      expect(response.status).to eq(200)
      expect(sync_run.reload).to be_pending
    end
  end

  describe "#check_catalog" do
    it "reports the catalogue upstream has loaded" do
      sign_in(admin)
      stub_catalog_stats(datasets: 13_683, package: "pkg-9")

      post "/admin/datasets/catalog/check.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["catalog"]).to include(
        "datasets" => 13_683,
        "package_sha256" => "pkg-9",
      )
    end
  end
end
