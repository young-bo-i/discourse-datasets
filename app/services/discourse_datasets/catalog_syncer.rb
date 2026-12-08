# frozen_string_literal: true

module DiscourseDatasets
  # Runs one sync in three phases, each saving its position so a paused or
  # interrupted run carries on where it stopped:
  #
  # 1. catalog: page through the whole upstream catalogue and record which
  #    datasets need their full record fetched (new, changed card, no live
  #    topic, outdated, or everything in a full sync).
  # 2. details: fetch those records and their images, then create or update
  #    the topics. Datasets that failed get one more try at the end.
  # 3. retire: mark datasets that upstream no longer lists as outdated.
  #
  # Datasets are flagged for fetching in the database, not in memory, so
  # memory stays flat however large the catalogue is.
  class CatalogSyncer
    class PausedError < StandardError
    end

    class CatalogChangedError < StandardError
    end

    DETAIL_BATCH_SIZE = 40
    # A batch at least this large where nothing came back makes the syncer
    # ask whether upstream itself is healthy before going on.
    OUTAGE_BATCH_SIZE = 5
    # Ranks are contiguous, so one dataset added near the top would change
    # every card after it; they are not part of the change check.
    VOLATILE_CARD_KEYS = %w[rank].freeze
    # Marks a dataset whose record stored fine but whose images did not, so
    # the next sync fetches it again without counting it as a failure.
    IMAGES_RETRY_DIGEST = "retry-images"
    STAT_KEYS = %w[
      listed
      new
      changed
      created
      updated
      unchanged
      skipped
      revived
      missing
      outdated
      images
      errors
    ].freeze

    def initialize(sync_run:, progress: nil, cancel_check: nil)
      @run = sync_run
      @progress = progress
      @cancel_check = cancel_check
      @checkpoint = (sync_run.checkpoint || {}).dup
      @stats = STAT_KEYS.index_with(0).merge((sync_run.stats || {}).slice(*STAT_KEYS))
    end

    def run!
      @category = Dataset.category
      raise I18n.t("discourse_datasets.errors.missing_category") if @category.nil?

      @throttle = RequestThrottle.new
      @client = ApiClient.new(throttle: @throttle)
      @started_at = monotonic_now
      @processed_at_start = @checkpoint["processed"].to_i

      walk_catalog if @run.phase_catalog?
      fetch_details if @run.phase_details?
      retire_missing if @run.phase_retire?
      TagManager.reconcile_counts!

      @stats
    ensure
      @client&.finish!
      @fetcher&.finish!
    end

    private

    def walk_catalog
      page = @checkpoint["catalog_page"].to_i
      @run.update_columns(catalog: catalog_version(@client.catalog_stats)) if page.zero?
      limit = @run.limit_count
      page_size = [limit, ApiClient::SEARCH_PAGE_SIZE].compact.min

      loop do
        check_cancel!
        page += 1
        data = @client.search_page(page: page, page_size: page_size)
        items = Array(data["items"])
        items = items.first(limit - @stats["listed"]) if limit
        record_cards(items)

        @checkpoint["catalog_page"] = page
        @checkpoint["processed"] = @stats["listed"]
        @checkpoint["total"] = [data["total"].to_i, limit].compact.min
        save_checkpoint
        report_progress
        break if data["has_more"] != true || items.empty?
        break if limit && @stats["listed"] >= limit
      end

      # A trial run only sees the start of the catalogue, so it can neither
      # check the catalogue is complete nor retire anything.
      verify_catalog! if !@run.trial?
      enter_phase(:details, total: Dataset.where(pending_sync_run_id: @run.id).count)
    end

    def record_cards(items)
      cards =
        items
          .filter_map do |item|
            next if !item.is_a?(Hash)
            slug = item["slug"].to_s.strip.downcase
            next if !Dataset::SLUG_FORMAT.match?(slug)

            {
              slug: slug,
              rank: item["rank"].to_i,
              name: clean_name(item["name"]).presence || slug,
              digest: Digest::MD5.hexdigest(item.except(*VOLATILE_CARD_KEYS).to_json),
            }
          end
          .uniq { |card| card[:slug] }
      return if cards.empty?

      existing =
        Dataset.where(slug: cards.map { |card| card[:slug] }).pluck(:slug, :card_digest).to_h
      cards.each do |card|
        if !existing.key?(card[:slug])
          @stats["new"] += 1
        elsif existing[card[:slug]] != card[:digest]
          @stats["changed"] += 1
        end
      end
      @stats["listed"] += cards.size

      upsert_cards(cards)
    end

    # New datasets, changed cards and datasets without a live page are queued
    # for this run, and so is everything not yet fetched by a full run. A
    # dataset still queued by an earlier, unfinished run is queued again.
    # A trashed topic counts as live: an admin removed it on purpose.
    #
    # All cards travel in one bind. Values spliced into the SQL text would be
    # scanned for bind markers again, and a name like "MS:COCO" breaks that.
    def upsert_cards(cards)
      DB.exec(
        <<~SQL,
        INSERT INTO discourse_datasets_datasets
          (slug, rank, name, card_digest, seen_sync_run_id, pending_sync_run_id, created_at, updated_at)
        SELECT card.slug, card.rank, card.name, card.digest, :run_id, :run_id, :now, :now
        FROM jsonb_to_recordset(:cards::jsonb) AS card(slug text, rank integer, name text, digest text)
        ON CONFLICT (slug) DO UPDATE SET
          rank = EXCLUDED.rank,
          seen_sync_run_id = :run_id,
          pending_sync_run_id = CASE
            WHEN (:full AND (discourse_datasets_datasets.fetched_at IS NULL
                             OR discourse_datasets_datasets.fetched_at < :run_started_at))
              OR discourse_datasets_datasets.card_digest <> EXCLUDED.card_digest
              OR discourse_datasets_datasets.topic_id IS NULL
              OR NOT EXISTS (
                SELECT 1 FROM topics t WHERE t.id = discourse_datasets_datasets.topic_id
              )
              OR discourse_datasets_datasets.outdated_at IS NOT NULL
              OR discourse_datasets_datasets.pending_sync_run_id IS NOT NULL
            THEN :run_id
            ELSE NULL
          END,
          card_digest = EXCLUDED.card_digest,
          updated_at = :now
      SQL
        cards: cards.to_json,
        run_id: @run.id,
        full: @run.mode_full?,
        run_started_at: @run.started_at || Time.current,
        now: Time.current,
      )
    end

    # Retiring datasets is only safe after seeing the whole catalogue of one
    # version. A catalogue replaced mid-walk reshuffles the pages, so some
    # datasets would look gone when they are not. An empty catalogue is never
    # real either, and trusting one would mark every dataset outdated.
    def verify_catalog!
      listed = Dataset.where(seen_sync_run_id: @run.id).count
      expected = @checkpoint["total"].to_i
      version = catalog_version(@client.catalog_stats)
      complete = expected.positive? && listed >= expected && version["datasets"].to_i == expected
      return if complete && same_package?(version)

      restart_walk!(
        I18n.t(
          "discourse_datasets.sync.errors.catalog_changed",
          listed: listed,
          expected: expected,
        ),
      )
    end

    def fetch_details
      @fetcher = DetailFetcher.new(throttle: @throttle)
      @upserter = TopicUpserter.new(category: @category)

      loop do
        check_cancel!
        batch =
          Dataset
            .where(pending_sync_run_id: @run.id)
            .order(:rank, :id)
            .limit(DETAIL_BATCH_SIZE)
            .to_a
        if batch.empty?
          break if !retry_failures_once
          next
        end

        results = @fetcher.fetch(batch.map(&:slug))
        check_upstream!(batch, results)

        batch.each { |dataset| apply_result(dataset, results[dataset.slug]) }
        @checkpoint["processed"] = @checkpoint["processed"].to_i + batch.size
        save_checkpoint
        report_progress
      end

      enter_phase(@run.trial? ? :finished : :retire, total: 0)
    end

    # Nothing in a large batch came back. A dead upstream raises here, and a
    # replaced catalogue means starting over. Datasets that are listed but
    # all missing contradict the walk, so the run stops rather than retire
    # them. Only errors on a healthy, unchanged upstream are the datasets'
    # own, and the run carries on.
    def check_upstream!(batch, results)
      return if batch.size < OUTAGE_BATCH_SIZE
      return if results.values.any?(&:record)

      version = catalog_version(@client.catalog_stats)
      if !same_package?(version)
        restart_walk!(I18n.t("discourse_datasets.sync.errors.catalog_replaced"))
      end
      return if results.values.any?(&:error)

      raise ApiClient::Error,
            I18n.t("discourse_datasets.sync.errors.listed_but_missing", count: batch.size)
    end

    # Most failures are passing hiccups, so failed datasets get one more try
    # once everything else is done. The error count then only keeps those
    # that failed again.
    def retry_failures_once
      return false if @checkpoint["retried_failures"]

      @checkpoint["retried_failures"] = true
      count =
        Dataset.where(seen_sync_run_id: @run.id, card_digest: "").update_all(
          pending_sync_run_id: @run.id,
        )
      @stats["errors"] = [@stats["errors"] - count, 0].max
      @checkpoint["total"] = @checkpoint["total"].to_i + count
      save_checkpoint
      count.positive?
    end

    def apply_result(dataset, result)
      if result.nil? || result.error
        record_failure(dataset, result&.error)
      elsif result.record.nil?
        # Gone between the catalogue walk and now; the retire phase takes it.
        @stats["missing"] += 1
        dataset.update_columns(pending_sync_run_id: nil, seen_sync_run_id: nil)
      else
        store(dataset, result)
      end
    end

    def store(dataset, result)
      normalized = RecordNormalizer.normalize(result.record)
      if normalized[:slug] != dataset.slug
        raise ArgumentError, "upstream answered #{normalized[:slug]} for #{dataset.slug}"
      end

      if normalized[:images].present? && result.images.present?
        normalized[:images] = ImageImporter.attach(dataset.slug, normalized[:images], result.images)
        @stats["images"] += normalized[:images].count { |image| image[:upload_id] }
      end

      was_outdated = dataset.outdated?
      # The dataset row is locked before the post, the same order the
      # re-renderer uses, so neither can write a stale page over the other.
      outcome =
        Dataset.transaction do
          dataset.lock!
          @upserter.upsert!(dataset, normalized)
        end
      @stats[outcome.to_s] += 1
      @stats["revived"] += 1 if was_outdated && outcome != :skipped

      columns = { pending_sync_run_id: nil }
      columns[:card_digest] = IMAGES_RETRY_DIGEST if result.image_failures.to_i.positive?
      dataset.update_columns(columns)
    rescue StandardError => e
      record_failure(dataset, e)
    end

    # Clearing the card digest makes the next sync fetch the dataset again
    # instead of trusting a card it never stored.
    def record_failure(dataset, error)
      @stats["errors"] += 1
      Rails.logger.warn(
        "[DiscourseDatasets::CatalogSyncer] #{dataset.slug} failed: " \
          "#{error&.class}: #{error&.message}",
      )
      dataset.update_columns(pending_sync_run_id: nil, card_digest: "")
    end

    def retire_missing
      # Datasets that were missing when fetched only count as gone while the
      # catalogue is still the one the walk saw.
      version = catalog_version(@client.catalog_stats)
      if !same_package?(version)
        restart_walk!(I18n.t("discourse_datasets.sync.errors.catalog_replaced"))
      end

      marker = OutdatedMarker.new
      scope =
        Dataset
          .with_topic
          .where(outdated_at: nil)
          .where("seen_sync_run_id IS DISTINCT FROM ?", @run.id)
      @checkpoint["total"] = @checkpoint["processed"].to_i + scope.count

      scope.find_each.with_index do |dataset, index|
        check_cancel!
        @stats["outdated"] += 1 if marker.mark!(dataset)
        @checkpoint["processed"] = @checkpoint["processed"].to_i + 1
        if (index + 1) % 100 == 0
          save_checkpoint
          report_progress
        end
      end

      enter_phase(:finished, total: 0)
    end

    # The catalogue changed under this run. Resuming walks it again from the
    # start, instead of retrying a check that can never pass for the old
    # snapshot; datasets this run already fetched are not fetched again.
    def restart_walk!(message)
      @checkpoint.merge!("catalog_page" => 0, "processed" => 0, "total" => 0)
      @checkpoint.delete("retried_failures")
      %w[listed new changed].each { |key| @stats[key] = 0 }
      @run.update_columns(phase: :catalog)
      save_checkpoint
      raise CatalogChangedError, message
    end

    def same_package?(version)
      version["package_sha256"] == @run.catalog["package_sha256"]
    end

    def enter_phase(phase, total:)
      @checkpoint["processed"] = 0
      @checkpoint["total"] = total
      @processed_at_start = 0
      @started_at = monotonic_now
      @run.update_columns(phase: phase)
      save_checkpoint
      report_progress
    end

    def catalog_version(stats)
      stats.to_h.slice("datasets", "built_at", "imported_at", "package_sha256")
    end

    # NUL and other control characters cannot be stored in a Postgres text
    # column, and are never part of a real name.
    def clean_name(value)
      value.to_s.gsub(/[[:cntrl:]]/, " ").squish.truncate(255)
    end

    def check_cancel!
      raise PausedError if @cancel_check&.call
    end

    def save_checkpoint
      @run.update_columns(
        checkpoint: @checkpoint.merge("heartbeat" => Time.current.to_i),
        stats: @stats,
        updated_at: Time.current,
      )
    end

    def report_progress
      return if @progress.nil?

      processed = @checkpoint["processed"].to_i
      total = [@checkpoint["total"].to_i, processed].max
      elapsed = monotonic_now - @started_at
      speed = elapsed.positive? ? (processed - @processed_at_start) / elapsed : 0
      @progress.call(
        phase: @run.phase,
        processed: processed,
        total: total,
        speed: speed.round(1),
        eta_seconds: speed.positive? ? ((total - processed) / speed).round : nil,
        stats: @stats,
      )
    end

    def monotonic_now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
