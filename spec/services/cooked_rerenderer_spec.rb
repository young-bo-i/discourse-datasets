# frozen_string_literal: true

RSpec.describe DiscourseDatasets::CookedRerenderer do
  fab!(:category)

  let(:dataset) { DiscourseDatasets::Dataset.create!(slug: "mnist", rank: 3) }

  before do
    configure_dataset_plugin(category)
    SiteSetting.tagging_enabled = true
    DiscourseDatasets::TopicUpserter.new(category: category).upsert!(
      dataset,
      DiscourseDatasets::RecordNormalizer.normalize(upstream_record),
    )
    dataset.reload
  end

  describe "#rerender_all!" do
    it "rewrites pages and tags from the stored records without moving updated_at" do
      topic = dataset.topic
      topic.first_post.update_columns(cooked: "<p>stale</p>")
      TopicTag.where(topic_id: topic.id).delete_all
      topic.update_columns(updated_at: 2.days.ago)

      expect { described_class.new.rerender_all! }.not_to change { topic.reload.updated_at }

      expect(topic.first_post.reload.cooked).to include('class="ds-dataset d-wrap"')
      expect(topic.tags.map(&:name)).to contain_exactly("vision-datasets", "open-licence", "images")
    end
  end

  describe "#rerender!" do
    it "leaves the page alone when the record changed after it was loaded" do
      stale = DiscourseDatasets::Dataset.find(dataset.id)
      dataset.update_columns(data_digest: "newer")
      dataset.topic.first_post.update_columns(cooked: "<p>newer page</p>")

      expect(described_class.new.rerender!(stale)).to eq(false)
      expect(dataset.topic.first_post.reload.cooked).to eq("<p>newer page</p>")
    end
  end
end
