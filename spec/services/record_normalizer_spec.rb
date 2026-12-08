# frozen_string_literal: true

RSpec.describe DiscourseDatasets::RecordNormalizer do
  describe ".normalize" do
    it "keeps the fields the page needs, typed and in upstream order" do
      normalized = described_class.normalize(upstream_record)

      expect(normalized).to include(
        slug: "mnist",
        name: "MNIST",
        source: "pwc",
        theme_name: "计算机视觉",
        introduced_year: 1998,
        samples_allowed: true,
        license: {
          id: "MIT",
          name: "mit",
          group: "open",
        },
        ids: {
          hf_repo: "ylecun/mnist",
        },
      )
      expect(normalized[:counts]).to include(rows: 70_000, num_papers: 7651, citation_count: 58_262)
      expect(normalized.dig(:paper, :counts_by_year).map { |entry| entry[:year] }).to eq(
        [2024, 2025, 2026],
      )
      expect(normalized.dig(:scale, :splits)).to contain_exactly(
        { name: "train", rows: 60_000, bytes: 17_223_300 },
        { name: "test", rows: 10_000, bytes: 2_875_182 },
      )
      expect(normalized.dig(:sample, :rows).first).to eq([{ image: 0 }, "5"])
      expect(normalized.dig(:sample, :rows).last).to eq([{ media: "image" }, "9"])
      expect(normalized[:related].map { |related| related[:slug] }).to eq(%w[fashion-mnist stl-10])
      expect(normalized[:images].first).to eq(index: 0, mime: "image/jpeg", width: 28, height: 28)
      # The curated position shifts whenever a dataset is added above it.
      expect(normalized).not_to have_key(:rank)
    end

    it "drops unknown keys, unsafe links and malformed values" do
      record =
        upstream_record(
          homepage: "javascript:alert(1)",
          unexpected: "value",
          links: [
            { kind: "homepage", url: "javascript:alert(1)" },
            { kind: "paper", url: "https://doi.org/10.1109/5.726791" },
            { kind: "made-up", url: "https://example.com" },
          ],
          paper: {
            title: "A paper",
            doi: "not-a-doi",
          },
          related: [{ slug: "../../etc", name: "Bad" }, { slug: "good-one", name: "Good" }],
          description: "x" * 9_000,
        )

      normalized = described_class.normalize(record)

      expect(normalized).not_to have_key(:unexpected)
      expect(normalized).not_to have_key(:homepage)
      expect(normalized[:links]).to eq([{ kind: "paper", url: "https://doi.org/10.1109/5.726791" }])
      expect(normalized[:paper]).to eq(title: "A paper")
      expect(normalized[:related].map { |related| related[:slug] }).to eq(%w[good-one])
      expect(normalized[:description].length).to eq(8_000)
    end

    it "refuses a record without a usable slug or name" do
      expect { described_class.normalize(upstream_record(slug: "Not A Slug")) }.to raise_error(
        ArgumentError,
      )
      expect { described_class.normalize(upstream_record(name: " ")) }.to raise_error(ArgumentError)
    end
  end
end
