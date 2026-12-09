# frozen_string_literal: true

RSpec.describe DiscourseDatasets::Tasks do
  # TestSetup resets the locale before the next example.
  before { I18n.locale = :zh_CN }

  describe ".label" do
    it "translates known tasks and translation pairs, and leaves others unlabelled" do
      expect(described_class.label("Image Classification")).to eq("图像分类")
      expect(described_class.label("Fine-Grained Image Classification")).to eq("细粒度图像分类")
      expect(described_class.label("Translation de-en")).to eq("翻译（de→en）")
      expect(described_class.label("Türkçe Görüntü Altyazılama")).to be_nil
      expect(described_class.label("")).to be_nil
    end
  end

  describe ".primary" do
    it "drops tasks whose own theme differs from the dataset's" do
      data = {
        theme: "vision",
        tasks: ["Image Classification", "Speech Recognition", "Rotated MNIST"],
        task_pages: [
          { name: "Image Classification", main_theme: "vision" },
          { name: "Speech Recognition", main_theme: "speech" },
        ],
      }

      expect(described_class.primary(data)).to eq(["Image Classification", "Rotated MNIST"])
    end
  end

  describe ".primary_labels" do
    it "keeps the translated main tasks, up to the limit" do
      data = {
        theme: "nlp",
        tasks: ["Rare Task", "Question Answering", "Text Classification", "Machine Translation"],
      }

      expect(described_class.primary_labels(data, limit: 2)).to eq(%w[问答 文本分类])
    end
  end
end
