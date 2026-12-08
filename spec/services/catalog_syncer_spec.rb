# frozen_string_literal: true

RSpec.describe DiscourseDatasets::CatalogSyncer do
  fab!(:admin)
  fab!(:category)

  let(:cards) { [upstream_card(slug: "mnist", rank: 1), upstream_card(slug: "cifar-10", rank: 2)] }

  before do
    configure_dataset_plugin(category)
    DiscourseDatasets::RequestThrottle.any_instance.stubs(:throttle!)
    DiscourseDatasets::ApiClient.any_instance.stubs(:sleep)
  end

  def run_sync(mode: :incremental, limit: nil)
    sync_run =
      DiscourseDatasets::SyncRun.create!(
        user: admin,
        mode: mode,
        status: :processing,
        limit_count: limit,
      )
    stats = described_class.new(sync_run: sync_run).run!
    [sync_run.reload, stats]
  end

  def stub_records(*slugs)
    slugs.each { |slug| stub_dataset_record(upstream_record(slug: slug, name: slug.upcase)) }
  end

  describe "#run!" do
    it "creates a topic for every dataset in the catalogue" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")

      sync_run, stats = run_sync

      expect(stats).to include("listed" => 2, "new" => 2, "created" => 2, "errors" => 0)
      expect(sync_run.catalog).to include("package_sha256" => "pkg-1", "datasets" => 2)
      expect(DiscourseDatasets::Dataset.with_topic.pluck(:slug)).to contain_exactly(
        "mnist",
        "cifar-10",
      )
      expect(DiscourseDatasets::Dataset.where.not(pending_sync_run_id: nil)).to be_empty
    end

    it "fetches only changed datasets in an incremental sync, and all of them in a full one" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      changed_cards = [cards.first, cards.last.merge("num_papers" => 5)]
      stub_catalog_page(changed_cards)

      _, incremental = run_sync
      expect(incremental).to include("changed" => 1, "unchanged" => 1, "updated" => 0)
      expect(incremental["created"] + incremental["updated"] + incremental["unchanged"]).to eq(1)

      _, full = run_sync(mode: :full)
      expect(full["unchanged"]).to eq(2)
    end

    it "marks datasets upstream stopped listing as outdated, and revives them when they return" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      stub_catalog_stats(datasets: 1, package: "pkg-2")
      stub_catalog_page([cards.first])
      _, stats = run_sync

      cifar = DiscourseDatasets::Dataset.find_by(slug: "cifar-10")
      expect(stats["outdated"]).to eq(1)
      expect(cifar.outdated_at).to be_present
      expect(cifar.topic.first_post.cooked).to include("ds-notice")

      stub_catalog_stats(datasets: 2, package: "pkg-3")
      stub_catalog_page(cards)
      _, stats = run_sync

      expect(stats["revived"]).to eq(1)
      expect(cifar.reload.outdated_at).to be_nil
    end

    it "syncs only the first datasets in a trial run, and retires nothing" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      trial_page =
        stub_catalog_page([cards.first], total: 2, has_more: true).with(
          body: hash_including("page_size" => 1),
        )
      _, stats = run_sync(mode: :full, limit: 1)

      expect(trial_page).to have_been_requested.once
      expect(stats).to include("listed" => 1, "unchanged" => 1, "outdated" => 0)
      expect(DiscourseDatasets::Dataset.outdated).to be_empty
    end

    it "stops without retiring anything when the catalogue changes during the walk" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      stub_catalog_stats(datasets: 2, package: "pkg-2")
      stub_catalog_page([cards.first], total: 2)

      expect { run_sync }.to raise_error(described_class::CatalogChangedError)
      expect(DiscourseDatasets::Dataset.outdated).to be_empty
    end

    it "records a failing dataset and retries it on the next sync" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist")
      stub_dataset_api(
        "/v1/dsc/datasets/get",
        request_body: hash_including("slug" => "cifar-10"),
        status: 400,
      )

      _, stats = run_sync

      expect(stats).to include("created" => 1, "errors" => 1)
      expect(DiscourseDatasets::Dataset.find_by(slug: "cifar-10").card_digest).to eq("")

      stub_records("cifar-10")
      _, stats = run_sync
      expect(stats).to include("created" => 1, "errors" => 0)
    end

    it "stores names that look like bind markers or carry control characters" do
      name = "MS:COCO :now :full#{0.chr}x"
      stub_catalog_stats(datasets: 1)
      stub_catalog_page([upstream_card(slug: "ms-coco", rank: 1, name: name)])
      stub_dataset_record(upstream_record(slug: "ms-coco", name: name))

      _, stats = run_sync

      expect(stats).to include("listed" => 1, "created" => 1, "errors" => 0)
      # The stored name comes from the full record, whose normalizer drops control characters.
      expect(DiscourseDatasets::Dataset.find_by(slug: "ms-coco").name).to eq("MS:COCO :now :fullx")
    end

    it "does not fetch datasets again when only their ranks moved" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      stub_catalog_page([cards.first.merge("rank" => 2), cards.last.merge("rank" => 1)])
      _, stats = run_sync

      expect(stats).to include("changed" => 0, "unchanged" => 0, "updated" => 0)
      expect(
        a_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/get"),
      ).to have_been_made.twice
      expect(DiscourseDatasets::Dataset.find_by(slug: "cifar-10").rank).to eq(1)
    end

    it "stops without retiring anything when listed datasets all come back missing" do
      slugs = (1..5).map { |index| "dataset-#{index}" }
      five = slugs.each_with_index.map { |slug, index| upstream_card(slug: slug, rank: index + 1) }
      stub_catalog_stats(datasets: 5)
      stub_catalog_page(five)
      stub_records(*slugs)
      run_sync

      stub_dataset_api("/v1/dsc/datasets/get", status: 404)

      expect { run_sync(mode: :full) }.to raise_error(DiscourseDatasets::ApiClient::Error)
      expect(DiscourseDatasets::Dataset.outdated).to be_empty
      expect(DiscourseDatasets::Dataset.where(seen_sync_run_id: nil)).to be_empty
    end

    it "walks the catalogue again on resume when upstream replaced it before retiring" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync

      stats_for = ->(package) do
        {
          status: 200,
          headers: {
            "Content-Type" => "application/json",
          },
          body: { success: true, data: { "datasets" => 2, "package_sha256" => package } }.to_json,
        }
      end
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/meta/stats").to_return(
        stats_for.call("pkg-1"),
        stats_for.call("pkg-1"),
        stats_for.call("pkg-2"),
      )
      sync_run = DiscourseDatasets::SyncRun.create!(user: admin, status: :processing)

      expect { described_class.new(sync_run: sync_run).run! }.to raise_error(
        described_class::CatalogChangedError,
      )
      expect(sync_run.reload).to have_attributes(phase: "catalog")
      expect(sync_run.checkpoint["catalog_page"]).to eq(0)
      expect(DiscourseDatasets::Dataset.outdated).to be_empty
    end

    it "gives a failed dataset one more try before the run ends" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist")
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/get").with(
        body: hash_including("slug" => "cifar-10"),
      ).to_return(
        {
          status: 400,
          headers: {
            "Content-Type" => "application/json",
          },
          body: { success: false, error: { code: 400, message: "bad" } }.to_json,
        },
        {
          status: 200,
          headers: {
            "Content-Type" => "application/json",
          },
          body: { success: true, data: upstream_record(slug: "cifar-10") }.to_json,
        },
      )

      _, stats = run_sync

      expect(stats).to include("created" => 2, "errors" => 0)
    end

    it "recreates a topic that was deleted for good, on the next incremental sync" do
      stub_catalog_stats(datasets: 2)
      stub_catalog_page(cards)
      stub_records("mnist", "cifar-10")
      run_sync
      Topic.where(id: DiscourseDatasets::Dataset.find_by(slug: "mnist").topic_id).delete_all

      _, stats = run_sync

      expect(stats).to include("created" => 1)
      expect(DiscourseDatasets::Dataset.find_by(slug: "mnist").topic).to be_present
    end

    it "stops at once when upstream rejects the key" do
      stub_dataset_api("/v1/dsc/meta/stats", status: 401)

      expect { run_sync }.to raise_error(DiscourseDatasets::ApiClient::AuthError)
    end
  end
end
