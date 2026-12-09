# frozen_string_literal: true

RSpec.describe DiscourseDatasets::DatasetSummary do
  let(:data) { DiscourseDatasets::RecordNormalizer.normalize(upstream_record) }

  describe "#to_s" do
    it "describes the dataset in one sentence of whole clauses within the length limit" do
      summary = described_class.new(data).to_s

      expect(summary).to eq(
        "MNIST is a classic vision dataset; released in 1998; 70,000 samples; used by 7,651 papers.",
      )
      expect(summary.length).to be <= described_class::MAX_LENGTH
    end

    it "only calls widely used datasets classic" do
      rare = data.merge(counts: data[:counts].merge(num_papers: 3))

      expect(described_class.new(rare).to_s).to start_with("MNIST is a vision dataset;")
    end

    it "names the main tasks and what the page covers in the site's language" do
      SiteSetting.default_locale = "zh_CN"

      expect(described_class.new(data).to_s).to eq(
        "MNIST 是计算机视觉领域的经典数据集，常用于图像分类、图像生成、文本分类，1998 年发布，" \
          "共 70,000 个样本，被 7,651 篇论文使用。" \
          "本页介绍 MNIST 数据集的规模、字段结构、示例数据、下载与使用方法及引用格式。",
      )
    end

    it "does not present the catch-all theme as a field" do
      SiteSetting.default_locale = "zh_CN"
      other = data.merge(theme: "other", tasks: [])

      expect(described_class.new(other).to_s).to start_with("MNIST 是一个经典的机器学习数据集，1998 年发布，")
    end

    it "is empty without a name" do
      expect(described_class.new({}).to_s).to eq("")
    end
  end

  describe "#lead" do
    it "states every fact the record has" do
      expect(described_class.new(data).lead).to eq(
        "MNIST is a classic vision dataset; released in 1998; 70,000 samples, 10 classes; " \
          "19.2 MB of data; licensed MIT; used by 7,651 papers; introducing paper cited 58,262 times.",
      )
    end
  end
end
