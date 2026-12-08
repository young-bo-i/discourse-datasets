# frozen_string_literal: true

RSpec.describe DiscourseDatasets::ApiClient do
  subject(:client) do
    described_class.new(throttle: DiscourseDatasets::RequestThrottle.new(rate: 50))
  end

  before do
    SiteSetting.discourse_datasets_api_key = "sk-test"
    described_class.any_instance.stubs(:sleep)
  end

  describe "#dataset" do
    it "posts the slug with the bearer key and returns the record" do
      request =
        stub_dataset_api(
          "/v1/dsc/datasets/get",
          request_body: { slug: "mnist" }.to_json,
          data: upstream_record,
        ).with(headers: { "Authorization" => "Bearer sk-test" })

      expect(client.dataset("mnist")["name"]).to eq("MNIST")
      expect(request).to have_been_requested.once
    end

    it "returns nil for a dataset upstream does not have" do
      stub_dataset_api("/v1/dsc/datasets/get", status: 404)

      expect(client.dataset("gone")).to be_nil
    end

    it "treats a 404 that is not upstream's own answer as an error, not a missing dataset" do
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/get").to_return(
        status: 404,
        body: "<html><title>404 Not Found</title></html>",
        headers: {
          "Content-Type" => "text/html",
        },
      )

      expect { client.dataset("mnist") }.to raise_error(described_class::Error)
    end

    it "raises at once, without retrying, when the key is rejected" do
      unauthorized = stub_dataset_api("/v1/dsc/datasets/get", status: 401)

      expect { client.dataset("mnist") }.to raise_error(described_class::AuthError)
      expect(unauthorized).to have_been_requested.once
    end

    it "raises at once, without retrying, when the quota is used up" do
      over_quota = stub_dataset_api("/v1/dsc/datasets/get", status: 403)

      expect { client.dataset("mnist") }.to raise_error(described_class::QuotaError)
      expect(over_quota).to have_been_requested.once
    end

    it "waits and retries when rate limited" do
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/get").to_return(
        { status: 429, headers: { "Retry-After" => "2" }, body: { success: false }.to_json },
        {
          status: 200,
          headers: {
            "Content-Type" => "application/json",
          },
          body: { success: true, data: upstream_record }.to_json,
        },
      )

      expect(client.dataset("mnist")["slug"]).to eq("mnist")
    end

    it "gives up on a catalogue that is not loaded after a few tries" do
      unavailable = stub_dataset_api("/v1/dsc/datasets/get", status: 503)

      expect { client.dataset("mnist") }.to raise_error(described_class::CatalogUnavailableError)
      expect(unavailable).to have_been_requested.times(described_class::MAX_UNAVAILABLE_RETRIES + 1)
    end
  end

  describe "#image" do
    it "returns the image bytes and type" do
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/image").with(
        body: { slug: "mnist", index: 0 }.to_json,
      ).to_return(
        status: 200,
        body: "\xFF\xD8\xFFimage",
        headers: {
          "Content-Type" => "image/jpeg",
        },
      )

      image = client.image("mnist", 0)

      expect(image.mime).to eq("image/jpeg")
      expect(image.bytes.bytes.first(2)).to eq([0xFF, 0xD8])
    end

    it "rejects a response that is not one of the image types upstream stores" do
      stub_request(:post, "#{DatasetApiHelpers::API_BASE}/v1/dsc/datasets/image").to_return(
        status: 200,
        body: "<svg/>",
        headers: {
          "Content-Type" => "image/svg+xml",
        },
      )

      expect { client.image("mnist", 0) }.to raise_error(described_class::Error)
    end
  end
end
