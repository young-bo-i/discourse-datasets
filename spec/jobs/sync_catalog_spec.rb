# frozen_string_literal: true

RSpec.describe Jobs::DiscourseDatasets::SyncCatalog do
  fab!(:admin)
  fab!(:category)

  before do
    configure_dataset_plugin(category)
    DiscourseDatasets::RequestThrottle.any_instance.stubs(:throttle!)
    stub_catalog_stats(datasets: 1)
    stub_catalog_page([upstream_card(slug: "mnist", rank: 1)])
    stub_dataset_record(upstream_record)
  end

  describe "#execute" do
    it "runs a pending sync to completion and reports progress to the admin" do
      sync_run = DiscourseDatasets::SyncRun.create!(user: admin, status: :pending)

      messages =
        MessageBus.track_publish(described_class::CHANNEL) do
          described_class.new.execute(sync_run_id: sync_run.id)
        end

      expect(sync_run.reload).to have_attributes(status: "completed", phase: "finished")
      expect(DiscourseDatasets::Dataset.find_by(slug: "mnist").topic).to be_present
      expect(messages.map { |message| message.data[:status] }.last).to eq("completed")
      expect(messages.map(&:user_ids).uniq).to eq([[admin.id]])
    end

    it "waits for the lease when another job still holds it" do
      sync_run = DiscourseDatasets::SyncRun.create!(user: admin, status: :processing)
      Discourse.redis.set(DiscourseDatasets::SyncLease::KEY, "another-job", ex: 60)

      expect_enqueued_with(
        job: described_class,
        args: {
          sync_run_id: sync_run.id,
          lease_tries: 1,
        },
      ) { described_class.new.execute(sync_run_id: sync_run.id) }
      expect(sync_run.reload).to be_processing
    ensure
      Discourse.redis.del(DiscourseDatasets::SyncLease::KEY)
    end

    it "leaves a paused sync alone" do
      sync_run = DiscourseDatasets::SyncRun.create!(user: admin, status: :paused)

      described_class.new.execute(sync_run_id: sync_run.id)

      expect(sync_run.reload).to be_paused
      expect(DiscourseDatasets::Dataset.count).to eq(0)
    end

    it "records the failure when upstream refuses the key" do
      stub_dataset_api("/v1/dsc/meta/stats", status: 401)
      sync_run = DiscourseDatasets::SyncRun.create!(user: admin, status: :pending)

      described_class.new.execute(sync_run_id: sync_run.id)

      expect(sync_run.reload).to have_attributes(
        status: "failed",
        error_message: I18n.t("discourse_datasets.errors.invalid_api_key"),
      )
    end
  end
end
