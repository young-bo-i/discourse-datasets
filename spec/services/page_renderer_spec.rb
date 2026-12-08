# frozen_string_literal: true

RSpec.describe DiscourseDatasets::PageRenderer do
  fab!(:category) { Fabricate(:category, name: "数据集") }

  let(:data) { DiscourseDatasets::RecordNormalizer.normalize(upstream_record) }

  before { SiteSetting.discourse_datasets_category_id = category.id }

  def render(data, **options)
    described_class.new(data, category: category).render(**options)
  end

  describe "#render" do
    it "renders the dataset page sections from the record" do
      html = Nokogiri::HTML5.fragment(render(data))

      expect(html.at_css("article.ds-dataset.d-wrap")["data-dataset"]).to eq("mnist")
      expect(html.at_css(".ds-hero__title").text).to eq("MNIST")
      expect(html.css(".ds-section__title").map(&:text)).to eq(
        [
          "About",
          "Sample data",
          "Schema",
          "Size and splits",
          "Tasks",
          "Introducing paper",
          "Getting the data",
          "More details",
          "Similar datasets",
        ],
      )
      expect(html.css(".ds-figure__value").map(&:text)).to include("70,000", "7,651")
      expect(html.css(".ds-related__card").map { |card| card["href"] }).to eq(
        %w[/datasets/fashion-mnist /datasets/stl-10],
      )
      expect(html.at_css("pre code.lang-python").text).to include('load_dataset("ylecun/mnist")')
      expect(html.at_css(".ds-notice")).to be_nil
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
      expect(
        Nokogiri::HTML5.fragment(render(data, outdated: true)).at_css(".ds-notice"),
      ).to be_present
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
      expect(html.at_css(".ds-hero__media[class~='--tiny'] img")["src"]).to include(upload.url)
      expect(html.css(".ds-sample__image").size).to eq(2)
    end
  end
end
