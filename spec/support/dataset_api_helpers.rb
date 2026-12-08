# frozen_string_literal: true

module DatasetApiHelpers
  API_BASE = "https://www.minicod.com"

  def dataset_fixture(name)
    JSON.parse(File.read(File.expand_path("../fixtures/#{name}.json", __dir__))).fetch("data")
  end

  # A full upstream record based on the MNIST example from the API doc.
  def upstream_record(slug: "mnist", **overrides)
    dataset_fixture("dataset_mnist").merge("slug" => slug).merge(overrides.deep_stringify_keys)
  end

  def upstream_card(slug:, rank:, **overrides)
    {
      "slug" => slug,
      "name" => slug.upcase,
      "source" => "pwc",
      "rank" => rank,
      "theme" => "vision",
      "license_group" => "open",
      "page_url" => "#{API_BASE}/zh/datasets/#{slug}",
    }.merge(overrides.deep_stringify_keys)
  end

  def stub_dataset_api(path, data: nil, status: 200, body: nil, request_body: nil)
    request = stub_request(:post, "#{API_BASE}#{path}")
    request = request.with(body: request_body) if request_body
    payload =
      body ||
        if status == 200
          { success: true, data: data }
        else
          { success: false, error: { code: status, message: "HTTP #{status}" } }
        end
    request.to_return(
      status: status,
      body: payload.to_json,
      headers: {
        "Content-Type" => "application/json",
      },
    )
  end

  def stub_catalog_stats(datasets:, package: "pkg-1")
    stub_dataset_api(
      "/v1/dsc/meta/stats",
      data: {
        "datasets" => datasets,
        "built_at" => "2026-10-16",
        "imported_at" => "2026-10-16T15:14:34Z",
        "package_sha256" => package,
      },
    )
  end

  def stub_catalog_page(cards, page: 1, total: cards.size, has_more: false)
    stub_dataset_api(
      "/v1/dsc/datasets/search",
      request_body: hash_including("page" => page),
      data: {
        "items" => cards,
        "total" => total,
        "page" => page,
        "page_size" => 100,
        "has_more" => has_more,
      },
    )
  end

  def stub_dataset_record(record)
    stub_dataset_api(
      "/v1/dsc/datasets/get",
      request_body: hash_including("slug" => record["slug"]),
      data: record,
    )
  end

  def configure_dataset_plugin(category)
    SiteSetting.discourse_datasets_enabled = true
    SiteSetting.discourse_datasets_category_id = category.id
    SiteSetting.discourse_datasets_api_key = "sk-test"
    SiteSetting.discourse_datasets_import_images = false
  end
end

RSpec.configure { |config| config.include DatasetApiHelpers }
