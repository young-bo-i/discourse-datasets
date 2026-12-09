# frozen_string_literal: true

RSpec.describe DiscourseDatasets::TopicUpserter do
  fab!(:category)

  let(:upserter) { described_class.new(category: category) }
  let(:dataset) { DiscourseDatasets::Dataset.create!(slug: "mnist", rank: 3) }
  let(:normalized) { DiscourseDatasets::RecordNormalizer.normalize(upstream_record) }

  before do
    configure_dataset_plugin(category)
    SiteSetting.tagging_enabled = true
  end

  describe "#upsert!" do
    it "creates the dataset topic with the rendered page" do
      expect(upserter.upsert!(dataset, normalized)).to eq(:created)

      topic = dataset.reload.topic
      expect(topic).to have_attributes(category_id: category.id, title: "MNIST dataset")
      expect(topic.first_post.cooked).to include('class="ds-dataset d-wrap"')
      expect(topic.excerpt).to eq(dataset.summary)
      expect(topic.tags.map(&:name)).to contain_exactly("vision-datasets", "open-licence", "images")
      expect(dataset).to have_attributes(
        name: "MNIST",
        data_digest: Digest::MD5.hexdigest(normalized.to_json),
        outdated_at: nil,
      )
    end

    it "keeps updated_at when a re-sync brings the same record" do
      upserter.upsert!(dataset, normalized)
      topic = dataset.reload.topic
      topic.update_columns(updated_at: 2.days.ago)

      expect { expect(upserter.upsert!(dataset, normalized)).to eq(:unchanged) }.not_to change {
        topic.reload.updated_at
      }
    end

    it "moves updated_at when the record changed" do
      upserter.upsert!(dataset, normalized)
      topic = dataset.reload.topic
      topic.update_columns(updated_at: 2.days.ago)

      changed = normalized.merge(summary: "A different summary.")

      expect(upserter.upsert!(dataset, changed)).to eq(:updated)
      expect(topic.reload.updated_at).to be > 1.minute.ago
    end

    it "revives an outdated dataset" do
      upserter.upsert!(dataset, normalized)
      dataset.update!(outdated_at: 1.day.ago)

      expect(upserter.upsert!(dataset, normalized)).to eq(:updated)
      expect(dataset.reload.outdated_at).to be_nil
      expect(dataset.topic.first_post.cooked).not_to include("ds-notice")
    end

    it "escapes the summary it writes as the topic excerpt" do
      hostile = normalized.merge(name: "<img src=x onerror=alert(1)>")

      upserter.upsert!(dataset, hostile)

      excerpt = dataset.reload.topic.excerpt
      expect(excerpt).to include("&lt;img src=x onerror=alert(1)&gt;")
      expect(excerpt).not_to include(hostile[:name])
    end

    it "leaves a topic an admin deleted alone, but keeps the record current" do
      upserter.upsert!(dataset, normalized)
      trashed = dataset.reload.topic
      trashed.trash!

      expect(upserter.upsert!(dataset, normalized.merge(summary: "Newer."))).to eq(:skipped)
      expect(dataset.reload).to have_attributes(topic_id: trashed.id)
      expect(dataset.data["summary"]).to eq("Newer.")
      expect(Topic.where(category: category).where.not(id: category.topic_id)).to be_empty
    end

    it "creates a new topic when the old one is gone for good" do
      upserter.upsert!(dataset, normalized)
      old_topic_id = dataset.reload.topic_id
      Topic.where(id: old_topic_id).delete_all

      expect(upserter.upsert!(dataset, normalized)).to eq(:created)
      expect(dataset.reload.topic_id).not_to eq(old_topic_id)
    end
  end
end
