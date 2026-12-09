# frozen_string_literal: true

RSpec.describe DiscourseDatasets::PageRenderer do
  fab!(:category) { Fabricate(:category, name: "数据集") }

  let(:data) { DiscourseDatasets::RecordNormalizer.normalize(upstream_record) }

  before { SiteSetting.discourse_datasets_category_id = category.id }

  def render(data, **options)
    described_class.new(data, category: category).render(**options)
  end

  def fragment(data, **options)
    Nokogiri::HTML5.fragment(render(data, **options))
  end

  describe "#render" do
    it "renders the dataset card from the record" do
      html = fragment(data)

      expect(html.at_css("article.ds-dataset.d-wrap")["data-dataset"]).to eq("mnist")
      expect(html.at_css(".ds-head__title").text).to eq("MNIST")
      expect(html.css(".ds-head__badges .ds-badge").map(&:text)).to include(
        "vision",
        "Open licence",
        "Released 1998",
      )
      expect(html.at_css(".ds-lead").text).to start_with("MNIST is a classic vision dataset")
      expect(html.css(".ds-section__title").map(&:text)).to eq(
        [
          "About MNIST",
          "Sample data",
          "Size",
          "Schema",
          "How to download and use MNIST",
          "Introducing paper",
          "Tasks",
          "MNIST dataset FAQ",
          "Datasets similar to MNIST",
        ],
      )
      expect(html.css(".ds-stat__value").map(&:text)).to include("70,000", "7,651")
      expect(html.css(".ds-card__title").map(&:text)).to include("Licence", "About this record")
      expect(html.css(".ds-faq__q").first.text).to eq("What is the MNIST dataset?")
      expect(html.css(".ds-related__card").map { |card| card["href"] }).to eq(
        %w[/datasets/fashion-mnist /datasets/stl-10],
      )
      expect(html.at_css("pre code.lang-python").text).to include('load_dataset("ylecun/mnist")')
      expect(html.css(".ds-loaders__item > a:first-child").map(&:text)).to eq(
        ["Hugging Face · ylecun/mnist", "pytorch.org", "tensorflow.org"],
      )
      expect(html.at_css(".ds-notice")).to be_nil
    end

    it "labels the data preview columns with their types and shows the split shares" do
      html = fragment(data)

      headers = html.css("table[class~='--sample'] th")
      expect(headers.map { |header| header.at_css(".ds-col").text }).to eq(%w[image label])
      expect(headers.map { |header| header.at_css(".ds-type")["class"] }).to eq(
        ["ds-type --media", "ds-type --label"],
      )
      expect(html.css(".ds-splits__legend li").map(&:text)).to eq(
        ["train 60,000 (85.7%)", "test 10,000 (14.3%)"],
      )
    end

    it "puts the main tasks in the header and keeps every task in the tasks section" do
      SiteSetting.tagging_enabled = true
      SiteSetting.default_locale = "zh_CN"
      html = I18n.with_locale(:zh_CN) { fragment(data) }

      expect(html.css(".ds-head__tags .ds-chip").map(&:text)).to eq(%w[图像 图像分类 图像生成 文本分类])
      expect(html.at_css(".ds-head__more").text).to eq("等 5 项任务")
      expect(html.css(".ds-section[class~='--tasks'] .ds-chip").size).to eq(5)
      expect(html.css(".ds-head__tags .ds-chip__link").map { |link| link["href"] }).to eq(
        %w[图像 图像分类数据集 图像生成数据集].map do |tag|
          "/tags#{category.url}/#{UrlHelper.encode_component(tag)}"
        end,
      )
    end

    it "escapes upstream text and drops links that are not http(s)" do
      hostile =
        data.merge(
          name: "<img src=x onerror=alert(1)>",
          description:
            "See javascript:alert(1) and <script>alert(1)</script> https://example.com/x.",
          license: {
            group: "open",
            name: "MIT",
            url: "javascript:alert(1)",
          },
        )

      html = render(hostile)

      expect(html).not_to include("<script>alert")
      expect(html).not_to include("<img src=x")
      expect(html).not_to include('href="javascript:')
      expect(html).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
      expect(Nokogiri::HTML5.fragment(html).css(".ds-prose a").map { |link| link["href"] }).to eq(
        ["https://example.com/x"],
      )
    end

    it "shows the outdated notice for a dataset upstream no longer lists" do
      expect(fragment(data, outdated: true).at_css(".ds-notice")).to be_present
    end

    it "renders imported sample images where the record refers to them" do
      upload = Fabricate(:image_upload, width: 28, height: 28)
      with_image =
        data.merge(images: data[:images].map { |image| image.merge(upload_id: upload.id) })

      html =
        Nokogiri::HTML5.fragment(
          described_class.new(
            with_image,
            category: category,
            uploads: described_class.uploads_for(with_image),
          ).render,
        )

      expect(html.css(".ds-gallery__item img").size).to eq(4)
      expect(html.at_css(".ds-head__media[class~='--tiny'] img")["src"]).to include(upload.url)
      expect(html.css(".ds-sample__image").size).to eq(2)
    end

    it "marks a dataset without an image with its initials" do
      expect(fragment(data).at_css(".ds-head__media[class~='--mark']").text).to eq("MNI")
    end
  end

  describe "#render_plain_text" do
    it "starts with the topic title and the lead" do
      text = described_class.new(data, category: category).render_plain_text

      expect(text).to start_with("MNIST dataset\n\nMNIST is a classic vision dataset")
      expect(text).to end_with("https://www.minicod.com/zh/datasets/mnist")
    end
  end
end
