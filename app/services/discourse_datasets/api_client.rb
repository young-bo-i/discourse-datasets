# frozen_string_literal: true

require "net/http"

module DiscourseDatasets
  # The one place that talks to the upstream dataset API (the `/v1/dsc/*`
  # routes in docs/minicod-openapi.json). Every route is a POST with a JSON
  # body and answers with a `{success, data | error}` envelope, except
  # `datasets/image`, which answers with the image bytes.
  #
  # Each call is billed, so failures that retrying cannot fix (a bad key, an
  # exhausted quota) raise at once instead of burning more calls.
  class ApiClient
    class Error < StandardError
    end

    class AuthError < Error
    end

    class QuotaError < Error
    end

    class CatalogUnavailableError < Error
    end

    Image = Struct.new(:bytes, :mime, keyword_init: true)

    SEARCH_PAGE_SIZE = 100
    IMAGE_TYPES = %w[image/jpeg image/png image/webp].freeze
    # Upstream stores at most 300 KB per image; anything far larger is not one of them.
    MAX_IMAGE_BYTES = 2.megabytes

    MAX_RETRIES = 5
    # A 503 also means "this deployment has no catalogue", which retrying
    # cannot fix, so it gets fewer attempts than a dropped connection.
    MAX_UNAVAILABLE_RETRIES = 2
    RETRYABLE_ERRORS = [
      Net::OpenTimeout,
      Net::ReadTimeout,
      OpenSSL::SSL::SSLError,
      Errno::ECONNRESET,
      Errno::ECONNREFUSED,
      Errno::EPIPE,
      EOFError,
      IOError,
      SocketError,
    ].freeze

    def self.api_key
      SiteSetting.discourse_datasets_api_key.to_s.strip
    end

    def self.configured?
      api_key.present?
    end

    def self.ensure_configured!
      raise AuthError, I18n.t("discourse_datasets.errors.missing_api_key") if !configured?
    end

    # The key and base URL are read here, on the caller's thread, so clients
    # handed to worker threads never touch site settings.
    def initialize(
      throttle: nil,
      read_timeout: 60,
      api_key: self.class.api_key,
      base_url: SiteSetting.discourse_datasets_api_base_url
    )
      @throttle = throttle || RequestThrottle.new
      @read_timeout = read_timeout
      @api_key = api_key
      @base_url = base_url.to_s.strip
      @http = nil
    end

    def finish!
      @http&.finish if @http&.started?
    rescue StandardError
      nil
    ensure
      @http = nil
    end

    # Size and version of the catalogue currently loaded upstream.
    def catalog_stats
      envelope_data(post("/v1/dsc/meta/stats", {}), "/v1/dsc/meta/stats")
    end

    # One page of dataset cards in curated order, the same order on every page
    # of a given catalogue version.
    def search_page(page:, page_size: SEARCH_PAGE_SIZE)
      path = "/v1/dsc/datasets/search"
      envelope_data(post(path, { sort: "rank", page: page, page_size: page_size }), path)
    end

    # The full record, or nil when upstream has no dataset with this slug.
    def dataset(slug)
      path = "/v1/dsc/datasets/get"
      response = post(path, { slug: slug })
      return if not_found?(response, path)

      envelope_data(response, path)
    end

    # One sample image, or nil when upstream has no image at this index.
    def image(slug, index)
      path = "/v1/dsc/datasets/image"
      response = post(path, { slug: slug, index: index })
      return if not_found?(response, path)
      raise_for_status!(response, path) if response.code.to_i != 200

      mime = response["Content-Type"].to_s.split(";").first.to_s.strip.downcase
      bytes = response.body.to_s
      if !IMAGE_TYPES.include?(mime) || bytes.empty? || bytes.bytesize > MAX_IMAGE_BYTES
        raise Error,
              I18n.t(
                "discourse_datasets.errors.unexpected_image",
                slug: slug,
                index: index,
                mime: mime.presence || "?",
                size: bytes.bytesize,
              )
      end

      Image.new(bytes: bytes, mime: mime)
    end

    private

    # Only upstream's own "not found" envelope counts. A 404 page from a proxy
    # in between says nothing about the dataset, and treating it as "gone"
    # would get the dataset marked outdated.
    def not_found?(response, path)
      return false if response.code.to_i != 404

      body = parse_json(response.body, path, strict: false)
      return true if body["success"] == false && body.dig("error", "code").to_i == 404

      raise Error, I18n.t("discourse_datasets.errors.unexpected_not_found", path: path)
    end

    def envelope_data(response, path)
      raise_for_status!(response, path) if response.code.to_i != 200

      body = parse_json(response.body, path)
      raise Error, error_message(body, path, response.code) if body["success"] != true

      body["data"]
    end

    def raise_for_status!(response, path)
      code = response.code.to_i
      body = parse_json(response.body, path, strict: false)
      message = error_message(body, path, code)

      case code
      when 401
        raise AuthError, I18n.t("discourse_datasets.errors.invalid_api_key")
      when 403
        raise QuotaError, I18n.t("discourse_datasets.errors.quota", message: message)
      when 503
        raise CatalogUnavailableError,
              I18n.t("discourse_datasets.errors.unavailable", message: message)
      else
        raise Error, message
      end
    end

    # Sends one request, retrying rate limits, upstream hiccups and dropped
    # connections. Any other status is left to the caller to interpret.
    def post(path, payload)
      attempts = 0
      unavailable_attempts = 0

      loop do
        attempts += 1
        response =
          begin
            send_request(path, payload)
          rescue *RETRYABLE_ERRORS => e
            if attempts > MAX_RETRIES
              raise Error,
                    I18n.t("discourse_datasets.errors.network", path: path, message: e.message)
            end

            finish!
            wait_before_retry(path, 3 * attempts, attempts, reason: e.class.name)
            next
          end

        wait =
          case response.code.to_i
          when 429
            retry_after(response) if attempts <= MAX_RETRIES
          when 503
            if unavailable_attempts < MAX_UNAVAILABLE_RETRIES
              unavailable_attempts += 1
              5 * unavailable_attempts
            end
          when 500, 502, 504
            3 * attempts if attempts <= MAX_RETRIES
          end
        return response if wait.nil?

        wait_before_retry(path, wait, attempts)
      end
    end

    def send_request(path, payload)
      @throttle.throttle!
      @http ||= build_connection

      request = Net::HTTP::Post.new("#{@base_path}#{path}")
      request["Authorization"] = "Bearer #{@api_key}"
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json, image/*"
      request["User-Agent"] = "Discourse-Datasets/1.0"
      request.body = payload.to_json
      @http.request(request)
    end

    def retry_after(response)
      header = response["Retry-After"].to_i
      return header.clamp(1, 120) if header.positive?

      details = parse_json(response.body, nil, strict: false).dig("error", "details")
      seconds = details.is_a?(Hash) ? details["retry_after"].to_f.ceil : 0
      seconds.positive? ? seconds.clamp(1, 120) : 5
    end

    def wait_before_retry(path, seconds, attempt, reason: nil)
      Rails.logger.warn(
        "[DiscourseDatasets::ApiClient] #{path} attempt #{attempt} failed" \
          "#{" (#{reason})" if reason}, retrying in #{seconds}s",
      )
      sleep(seconds)
    end

    def parse_json(body, path, strict: true)
      parsed = JSON.parse(body.to_s)
      parsed.is_a?(Hash) ? parsed : {}
    rescue JSON::ParserError => e
      if strict
        raise Error,
              I18n.t("discourse_datasets.errors.invalid_json", path: path, message: e.message)
      end
      {}
    end

    def error_message(body, path, code)
      error = body["error"].is_a?(Hash) ? body["error"] : {}
      details = error["details"]
      message = error["message"].presence || "HTTP #{code}"
      message = "#{message} (#{details.slice("param", "limit").to_json})" if details.is_a?(Hash) &&
        details.key?("param")
      "#{path}: #{message}"
    end

    def build_connection
      uri = URI.parse(@base_url)
      if !%w[http https].include?(uri.scheme) || uri.host.blank?
        raise Error, I18n.t("discourse_datasets.errors.invalid_base_url")
      end

      @base_path = uri.path.to_s.chomp("/")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = 15
      http.read_timeout = @read_timeout
      http.keep_alive_timeout = 30
      http.start
      http
    end
  end
end
