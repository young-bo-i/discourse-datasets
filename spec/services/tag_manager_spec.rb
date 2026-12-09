# frozen_string_literal: true

RSpec.describe DiscourseDatasets::TagManager do
  describe ".theme_name" do
    it "names known themes itself and falls back to upstream's name for others" do
      expect(described_class.theme_name(theme: "vision", theme_name: "Upstream vision")).to eq(
        "vision",
      )
      expect(described_class.theme_name(theme: "robotics", theme_name: "机器人")).to eq("机器人")
      expect(described_class.theme_name(theme: "robotics")).to eq("robotics")
      expect(described_class.theme_name(theme_name: "机器人")).to eq("机器人")
    end
  end

  describe ".domain_name" do
    it "leaves out the catch-all theme" do
      expect(described_class.domain_name(theme: "vision")).to eq("vision")
      expect(described_class.domain_name(theme: "other")).to be_nil
    end
  end

  describe ".tag_names" do
    it "keeps theme tags apart from modality tags and plain subject names" do
      SiteSetting.tagging_enabled = true

      names = described_class.tag_names(theme: "video", modalities: %w[Videos])

      expect(names[:theme]).to eq(["video-datasets"])
      expect(names[:modality]).to eq(["videos"])
    end

    it "tags the main tasks and stays within the site's tag limit" do
      SiteSetting.tagging_enabled = true
      SiteSetting.default_locale = "zh_CN"
      SiteSetting.max_tags_per_topic = 5
      data = {
        theme: "vision",
        license: {
          group: "open",
        },
        modalities: %w[Images Texts Videos],
        tasks: ["Image Classification", "Image Generation", "Object Detection"],
      }

      expect(described_class.tag_names(data)).to eq(
        theme: ["计算机视觉数据集"],
        license: ["开放许可"],
        modality: ["图像"],
        task: %w[图像分类数据集 图像生成数据集],
      )

      SiteSetting.max_tags_per_topic = 7
      expect(described_class.tag_names(data)[:modality]).to eq(%w[图像 文本 视频])
    end
  end

  describe "#apply!" do
    fab!(:topic)

    it "replaces the topic's dataset tags with the record's facets" do
      SiteSetting.tagging_enabled = true
      manager = described_class.new
      data = { theme: "nlp", license: { group: "noncommercial" }, modalities: %w[Texts Audio] }

      manager.apply!(topic, data)
      expect(topic.reload.tags.map(&:name)).to contain_exactly(
        "nlp-datasets",
        "non-commercial",
        "texts",
        "audio",
      )

      manager.apply!(topic, data.merge(modalities: %w[Texts]))
      expect(topic.reload.tags.map(&:name)).to contain_exactly(
        "nlp-datasets",
        "non-commercial",
        "texts",
      )
      expect(TagGroup.find_by(name: "Dataset licence").tags.map(&:name)).to eq(["non-commercial"])
    end

    describe "#prune_groups!" do
      fab!(:topic)

      it "drops tags it did not use from the dataset tag groups and keeps the tags" do
        SiteSetting.tagging_enabled = true
        manager = described_class.new
        manager.apply!(topic, { theme: "nlp", license: { group: "open" } })
        theme_group = TagGroup.find_by(name: "Dataset theme")
        stale = Fabricate(:tag, name: "old-theme-name")
        TagGroupMembership.create!(tag_group: theme_group, tag: stale)

        manager.prune_groups!

        expect(theme_group.reload.tags.map(&:name)).to eq(["nlp-datasets"])
        expect(Tag.exists?(stale.id)).to eq(true)
      end
    end
  end
end
