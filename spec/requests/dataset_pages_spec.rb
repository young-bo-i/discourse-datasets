# frozen_string_literal: true

RSpec.describe "Dataset pages" do
  fab!(:category)

  before do
    configure_dataset_plugin(category)
    SiteSetting.discourse_datasets_title_suffix = "Dataset facts"
  end

  let!(:dataset) do
    DiscourseDatasets::Dataset
      .create!(slug: "mnist", rank: 3)
      .tap do |dataset|
        DiscourseDatasets::TopicUpserter.new(category: category).upsert!(
          dataset,
          DiscourseDatasets::RecordNormalizer.normalize(upstream_record),
        )
      end
  end

  describe "GET /datasets/:slug" do
    it "redirects to the dataset's topic" do
      get "/datasets/mnist"

      expect(response).to redirect_to(dataset.topic.relative_url)
    end

    it "redirects clients that accept any type, as some crawlers do" do
      get "/datasets/mnist", headers: { "Accept" => "*/*" }

      expect(response).to redirect_to(dataset.topic.relative_url)
    end

    it "answers JSON for in-app navigation" do
      get "/datasets/MNIST.json"

      expect(response.parsed_body).to eq("url" => dataset.topic.relative_url)
    end

    it "is not found for a slug without a topic" do
      get "/datasets/unknown-dataset"

      expect(response.status).to eq(404)
    end
  end

  describe "the topic page" do
    it "adds the title keywords, the summary and Dataset structured data" do
      get dataset.topic.relative_url

      html = Nokogiri.HTML5(response.body)
      expect(html.at_css("title").text).to start_with("MNIST - Dataset facts")
      expect(html.at_css('meta[name="description"]')["content"]).to eq(dataset.summary)

      jsonld =
        html
          .css('script[type="application/ld+json"]')
          .map { |script| JSON.parse(script.text) }
          .find { |json| json["@type"] == "Dataset" }
      expect(jsonld).to include(
        "name" => "MNIST",
        "identifier" => "mnist",
        "license" => "https://spdx.org/licenses/MIT.html",
        "datePublished" => "1998",
      )
      expect(jsonld["creator"].first).to eq("@type" => "Person", "name" => "Y. Lecun")
      expect(jsonld["includedInDataCatalog"]["url"]).to end_with(category.url)
    end

    it "escapes a dataset name in the title exactly once" do
      other = DiscourseDatasets::Dataset.create!(slug: "cbt", rank: 9)
      DiscourseDatasets::TopicUpserter.new(category: category).upsert!(
        other,
        DiscourseDatasets::RecordNormalizer.normalize(
          upstream_record(slug: "cbt", name: "Children's Book Test & More"),
        ),
      )

      get other.reload.topic.relative_url

      expect(Nokogiri.HTML5(response.body).at_css("title").text).to start_with(
        "Children's Book Test & More - Dataset facts",
      )
    end

    it "leaves other topics alone" do
      topic = Fabricate(:topic)
      Fabricate(:post, topic: topic)

      get topic.relative_url

      expect(response.body).not_to include("Dataset facts")
      expect(response.body).not_to include('"@type":"Dataset"')
    end
  end

  describe "rebaking the first post" do
    it "puts the rendered page back" do
      post = dataset.topic.first_post
      post.rebake!
      Jobs::ProcessPost.new.execute(post_id: post.id)

      expect(post.reload.cooked).to include('class="ds-dataset d-wrap"')
    end
  end
end
