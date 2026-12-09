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

    it "renames topics to the current title rule" do
      topic = dataset.topic
      topic.update_columns(title: "MNIST", fancy_title: "MNIST", slug: "mnist")

      described_class.new.rerender_all!

      expect(topic.reload).to have_attributes(title: "MNIST dataset", slug: "mnist-dataset")
    end

    it "adds task tags in the site's language" do
      SiteSetting.default_locale = "zh_CN"

      described_class.new.rerender_all!

      expect(dataset.topic.reload.tags.map(&:name)).to contain_exactly(
        "计算机视觉数据集",
        "开放许可",
        "图像",
        "图像分类数据集",
        "图像生成数据集",
      )
      expect(TagGroup.find_by(name: "数据集任务").tags.map(&:name)).to contain_exactly(
        "图像分类数据集",
        "图像生成数据集",
      )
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
