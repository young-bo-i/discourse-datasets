# frozen_string_literal: true

RSpec.describe DiscourseDatasets::DatasetFaq do
  let(:data) { DiscourseDatasets::RecordNormalizer.normalize(upstream_record) }

  describe "#items" do
    it "answers the common questions from the record" do
      items = described_class.new(data).items

      expect(items.map(&:question)).to eq(
        [
          "What is the MNIST dataset?",
          "How many samples does MNIST have, and how big is it?",
          "Can MNIST be used commercially?",
          "How do I download MNIST?",
          "Which paper introduced MNIST?",
          "Which fields does MNIST have?",
        ],
      )
      expect(items[1].answer).to eq(
        "70,000 samples (train 60,000, test 10,000), about 19.2 MB of data, " \
          "a download of about 17.3 MB.",
      )
      expect(items[3].answer).to eq(
        'Load it with the Hugging Face datasets library: load_dataset("ylecun/mnist"); ' \
          "Download it from the homepage, yann.lecun.com.",
      )
    end

    it "only asks what the record can answer" do
      sparse = { name: "Tiny", license: { group: "unknown" } }

      expect(described_class.new(sparse).items.map(&:question)).to eq(
        ["Can Tiny be used commercially?"],
      )
    end

    it "does not answer what a dataset is with the catch-all theme" do
      record = { name: "SMAC", theme: "other", license: { group: "unknown" } }

      expect(described_class.new(record).items.map(&:question)).to eq(
        ["Can SMAC be used commercially?"],
      )
    end

    it "is empty without a name" do
      expect(described_class.new({}).items).to eq([])
    end
  end
end
