# frozen_string_literal: true

RSpec.describe DiscourseDatasets::DatasetSummary do
  describe "#to_s" do
    it "describes the dataset in one sentence of whole clauses within the length limit" do
      data = DiscourseDatasets::RecordNormalizer.normalize(upstream_record)

      summary = described_class.new(data).to_s

      expect(summary).to start_with("MNIST is a vision machine-learning dataset; released in 1998")
      expect(summary).to include("70,000 samples")
      expect(summary.length).to be <= described_class::MAX_LENGTH
      expect(summary).to end_with(".")
      expect(summary).not_to include("…")
    end

    it "is empty without a name" do
      expect(described_class.new({}).to_s).to eq("")
    end
  end
end
