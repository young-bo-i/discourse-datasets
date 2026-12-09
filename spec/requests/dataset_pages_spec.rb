# frozen_string_literal: true

RSpec.describe "Dataset pages" do
  fab!(:category)

  before do
    configure_dataset_plugin(category)
    SiteSetting.discourse_datasets_title_template = "{{title}}: {{focus}} dataset facts"
  end

  let!(:dataset) { create_dataset_topic("mnist", rank: 3) }

  def create_dataset_topic(slug, rank:, **overrides)
    DiscourseDatasets::Dataset
      .create!(slug: slug, rank: rank)
      .tap do |dataset|
        DiscourseDatasets::TopicUpserter.new(category: category).upsert!(
          dataset,
          DiscourseDatasets::RecordNormalizer.normalize(upstream_record(slug: slug, **overrides)),
        )
      end
      .reload
  end

  def json_ld(html)
    html.css('script[type="application/ld+json"]').map { |script| JSON.parse(script.text) }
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
    it "adds the title keywords, the summary, keywords and structured data" do
      get dataset.topic.relative_url

      html = Nokogiri.HTML5(response.body)
      expect(html.at_css("title").text).to start_with("MNIST dataset: vision dataset facts - ")
      expect(html.at_css('meta[name="description"]')["content"]).to eq(dataset.summary)
      expect(html.at_css('meta[name="keywords"]')["content"]).to eq(
        "MNIST, MNIST dataset, MNIST dataset download, MNIST dataset description, vision datasets",
      )

      jsonld = json_ld(html).find { |json| json["@type"] == "Dataset" }
      expect(jsonld).to include(
        "name" => "MNIST",
        "alternateName" => ["MNIST dataset"],
        "identifier" => "mnist",
        "license" => "https://spdx.org/licenses/MIT.html",
        "datePublished" => "1998",
      )
      expect(jsonld["creator"].first).to eq("@type" => "Person", "name" => "Y. Lecun")
      expect(jsonld["includedInDataCatalog"]["url"]).to end_with(category.url)

      faq = json_ld(html).find { |json| json["@type"] == "FAQPage" }
      expect(faq["mainEntity"].first).to include(
        "@type" => "Question",
        "name" => "What is the MNIST dataset?",
      )
      expect(faq["mainEntity"].first["acceptedAnswer"]["text"]).to eq("MNIST is a vision dataset.")
    end

    it "builds Chinese long-tail titles and keywords from the dataset's main tasks" do
      SiteSetting.default_locale = "zh_CN"
      SiteSetting.discourse_datasets_title_template = "{{title}}：{{focus}}数据集介绍与下载"
      chinese = create_dataset_topic("mnist-zh", rank: 4)

      get chinese.topic.relative_url

      html = Nokogiri.HTML5(response.body)
      expect(chinese.topic.title).to eq("MNIST 数据集")
      expect(html.at_css("title").text).to start_with("MNIST 数据集：图像分类数据集介绍与下载 - ")
      expect(html.at_css('meta[name="keywords"]')["content"]).to eq(
        "MNIST, MNIST 数据集, MNIST 数据集下载, MNIST 数据集介绍, MNIST dataset, " \
          "图像分类数据集, 图像生成数据集, 文本分类数据集, 计算机视觉数据集",
      )
      expect(html.at_css('meta[name="description"]')["content"]).to start_with(
        "MNIST 是计算机视觉领域的经典数据集，常用于图像分类、图像生成、文本分类",
      )
    end

    it "keeps the catch-all theme out of titles, summaries and keywords" do
      SiteSetting.default_locale = "zh_CN"
      SiteSetting.discourse_datasets_title_template = "{{title}}：{{focus}}数据集介绍与下载"
      smac =
        create_dataset_topic(
          "smac",
          rank: 5,
          name: "SMAC",
          theme: "other",
          tasks: [],
          task_pages: [],
        )

      get smac.topic.relative_url

      html = Nokogiri.HTML5(response.body)
      expect(html.at_css("title").text).to start_with("SMAC 数据集：机器学习数据集介绍与下载 - ")
      expect(html.at_css('meta[name="description"]')["content"]).to start_with(
        "SMAC 是一个经典的机器学习数据集，",
      )
      expect(html.at_css('meta[name="keywords"]')["content"]).to eq(
        "SMAC, SMAC 数据集, SMAC 数据集下载, SMAC 数据集介绍, SMAC dataset",
      )
      expect(json_ld(html).find { |json| json["@type"] == "Dataset" }["keywords"]).to eq(["Images"])
    end

    it "escapes a dataset name in the title exactly once" do
      other = create_dataset_topic("cbt", rank: 9, name: "Children's Book Test & More")

      get other.topic.relative_url

      expect(Nokogiri.HTML5(response.body).at_css("title").text).to start_with(
        "Children's Book Test & More dataset: vision dataset facts",
      )
    end

    it "leaves other topics alone" do
      topic = Fabricate(:topic)
      Fabricate(:post, topic: topic)

      get topic.relative_url

      expect(response.body).not_to include("dataset facts")
      expect(response.body).not_to include('"@type":"Dataset"')
      expect(response.body).not_to include('"@type":"FAQPage"')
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
