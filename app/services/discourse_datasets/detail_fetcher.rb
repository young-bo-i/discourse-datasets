# frozen_string_literal: true

module DiscourseDatasets
  # Fetches full records, and their sample images, for a batch of slugs over a
  # few connections that share one request budget. Only network work happens
  # on these threads; everything that touches the database stays on the
  # caller's thread.
  class DetailFetcher
    CONCURRENCY = 4
    FATAL_ERRORS = [
      ApiClient::AuthError,
      ApiClient::QuotaError,
      ApiClient::CatalogUnavailableError,
    ].freeze

    # `record` is nil when upstream no longer has the slug; `images` maps an
    # image index to the ApiClient::Image fetched for it.
    Result = Struct.new(:slug, :record, :images, :image_failures, :error, keyword_init: true)

    def initialize(throttle: RequestThrottle.new, import_images: ImageImporter.enabled?)
      @clients = Array.new(CONCURRENCY) { ApiClient.new(throttle: throttle) }
      @import_images = import_images
    end

    # Returns { slug => Result }. Errors that will fail every other request
    # too (bad key, exhausted quota, no catalogue) are raised instead.
    def fetch(slugs)
      queue = Queue.new
      slugs.each { |slug| queue << slug }
      queue.close

      results = {}
      fatal = nil
      mutex = Mutex.new
      db = RailsMultisite::ConnectionManagement.current_db

      threads =
        @clients
          .first([slugs.size, 1].max)
          .map do |client|
            Thread.new do
              RailsMultisite::ConnectionManagement.with_connection(db) do
                while (slug = queue.pop)
                  break if mutex.synchronize { fatal }

                  result = fetch_one(client, slug)
                  mutex.synchronize { results[slug] = result }
                end
              rescue *FATAL_ERRORS => e
                mutex.synchronize { fatal ||= e }
              end
            end
          end

      threads.each(&:join)
      raise fatal if fatal

      results
    end

    def finish!
      @clients.each(&:finish!)
    end

    private

    def fetch_one(client, slug)
      record = client.dataset(slug)
      return Result.new(slug: slug) if record.nil?

      images, image_failures = fetch_images(client, slug, record)
      Result.new(slug: slug, record: record, images: images, image_failures: image_failures)
    rescue *FATAL_ERRORS
      raise
    rescue StandardError => e
      Result.new(slug: slug, error: e)
    end

    # A failed image is not worth failing the dataset over: the page shows
    # one image fewer, and the count lets the next sync try it again.
    def fetch_images(client, slug, record)
      return {}, 0 if !@import_images || record["samples_allowed"] != true

      indexes =
        Array(record["images"]).filter_map do |image|
          index = image.is_a?(Hash) ? image["index"] : nil
          index if index.is_a?(Integer) && index.between?(0, 99)
        end

      failures = 0
      images =
        indexes
          .first(4)
          .uniq
          .index_with do |index|
            client.image(slug, index)
          rescue *FATAL_ERRORS
            raise
          rescue StandardError => e
            failures += 1
            Rails.logger.warn(
              "[DiscourseDatasets::DetailFetcher] #{slug} image #{index}: #{e.message}",
            )
            nil
          end
      [images, failures]
    end
  end
end
