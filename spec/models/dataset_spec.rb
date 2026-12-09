# frozen_string_literal: true

RSpec.describe DiscourseDatasets::Dataset do
  describe ".topic_title" do
    it "adds the dataset word unless the name already ends with one" do
      expect(described_class.topic_title("MNIST")).to eq("MNIST dataset")
      expect(described_class.topic_title("The Pile Dataset")).to eq("The Pile Dataset")
      expect(described_class.topic_title("Penn Treebank corpus")).to eq("Penn Treebank corpus")
      expect(described_class.topic_title("中文医疗数据集")).to eq("中文医疗数据集")
    end

    it "uses the site's language" do
      SiteSetting.default_locale = "zh_CN"

      expect(described_class.topic_title("MNIST")).to eq("MNIST 数据集")
    end
  end
end
