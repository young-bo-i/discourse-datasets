# frozen_string_literal: true

module DiscourseDatasets
  # Tags dataset topics by theme, licence group and modality, so the
  # category-scoped tag pages work as "browse by facet" listings. Tag names
  # are rendered in the site's default locale.
  #
  # Topic tags are written as a delta without TopicTag's per-row counter
  # callbacks; call `reconcile_counts!` once after a batch of changes.
  class TagManager
    GROUPS = %i[theme license modality task].freeze
    ONE_PER_TOPIC_GROUPS = %i[theme license].freeze
    MAX_MODALITY_TAGS = 3
    # Task tags give each common task a landing page ("图像分类数据集"), so
    # only a dataset's main, translated tasks get one.
    MAX_TASK_TAGS = 2
    # Upstream files datasets that fit no theme under "other". That works as
    # a tag and a badge, but in a sentence or a search term (「其他领域」,
    # 「其他数据集」) it says nothing.
    CATCH_ALL_THEME = "other"
    # Which tags stay when a dataset has more than max_tags_per_topic allows
    # (staff could not save the topic otherwise): [group, how many].
    LIMIT_ORDER = [
      [:theme, 1],
      [:license, 1],
      [:modality, 1],
      [:task, MAX_TASK_TAGS],
      [:modality, MAX_MODALITY_TAGS - 1],
    ].freeze

    def self.tag_names(data)
      return {} if !SiteSetting.tagging_enabled

      names =
        I18n.with_locale(SiteSetting.default_locale) do
          {
            theme: [theme_tag(data)],
            license: [
              I18n.t("discourse_datasets.tags.license.#{data.dig(:license, :group) || "unknown"}"),
            ],
            modality:
              Array(data[:modalities])
                .first(MAX_MODALITY_TAGS)
                .map { |value| modality_label(value) },
            task:
              Tasks
                .primary_labels(data, limit: MAX_TASK_TAGS)
                .map { |label| I18n.t("discourse_datasets.tags.task", name: label) },
          }.transform_values { |values| values.filter_map { |name| clean(name) }.uniq }
        end
      within_limit(names)
    end

    def self.within_limit(names)
      budget = SiteSetting.max_tags_per_topic
      kept = GROUPS.index_with { [] }
      LIMIT_ORDER.each do |group, count|
        taken = (names[group] - kept.values.flatten).first([count, budget].min)
        kept[group].concat(taken)
        budget -= taken.size
      end
      kept
    end

    # How a theme is shown on pages and in summaries. Known theme keys use
    # the site's own names, so tags stay put if upstream renames a theme;
    # unknown keys fall back to upstream's name.
    def self.theme_name(data)
      key = data[:theme].to_s
      return data[:theme_name].presence if key.blank?

      I18n.t("discourse_datasets.themes.#{key}", default: data[:theme_name].presence || key)
    end

    # The theme as a field of study, for generated text and keywords; nil
    # for the catch-all theme.
    def self.domain_name(data)
      theme_name(data) if data[:theme].to_s != CATCH_ALL_THEME
    end

    # Theme tags carry a suffix: bare subject names such as 医学 are also
    # used by other content (journal subjects), and some double as modalities.
    # Known themes may name their tag outright where the suffix reads badly.
    def self.theme_tag(data)
      name = theme_name(data)
      return if name.blank?

      I18n.t(
        "discourse_datasets.tags.themes.#{data[:theme]}",
        default: I18n.t("discourse_datasets.tags.theme", name: name),
      )
    end

    def self.modality_label(value)
      key = value.to_s.downcase.gsub(/[^a-z0-9]+/, "_").delete_prefix("_").delete_suffix("_")
      I18n.t("discourse_datasets.tags.modality.#{key}", default: value.to_s)
    end

    def self.clean(name)
      DiscourseTagging.clean_tag(name.to_s).presence
    end

    def self.reconcile_counts!
      return if !SiteSetting.tagging_enabled

      Tag.ensure_consistency!
      CategoryTagStat.ensure_consistency!
    end

    def initialize
      @tags = {}
      @groups = {}
      @used = Hash.new { |hash, group| hash[group] = Set.new }
    end

    def apply!(topic, data)
      apply_to_topic_id!(topic.id, data)
    end

    def apply_to_topic_id!(topic_id, data)
      return if !SiteSetting.tagging_enabled

      desired_ids =
        self
          .class
          .tag_names(data)
          .flat_map do |group, names|
            @used[group].merge(names)
            names.filter_map { |name| find_or_create_tag(group, name)&.id }
          end
      apply_delta!(topic_id, desired_ids)
    end

    # Once this manager has tagged every dataset, drops the tags it did not
    # use from the dataset tag groups, e.g. after tag names changed. Tags
    # themselves stay: other content may use them.
    def prune_groups!
      return if !SiteSetting.tagging_enabled

      GROUPS.each do |group|
        tag_group = TagGroup.find_by(name: self.class.group_name(group))
        next if tag_group.nil?

        keep_ids = Tag.where(name: @used[group].to_a).pluck(:id)
        TagGroupMembership.where(tag_group_id: tag_group.id).where.not(tag_id: keep_ids).delete_all
      end
    end

    def self.group_name(group)
      I18n.with_locale(SiteSetting.default_locale) do
        I18n.t("discourse_datasets.tags.groups.#{group}")
      end
    end

    private

    def apply_delta!(topic_id, desired_ids)
      desired = desired_ids.uniq.sort
      existing = TopicTag.where(topic_id: topic_id).pluck(:tag_id).sort
      return if existing == desired

      to_remove = existing - desired
      to_add = desired - existing
      TopicTag.where(topic_id: topic_id, tag_id: to_remove).delete_all if to_remove.any?
      return if to_add.empty?

      now = Time.current
      TopicTag.insert_all(
        to_add.map do |tag_id|
          { topic_id: topic_id, tag_id: tag_id, created_at: now, updated_at: now }
        end,
        unique_by: %i[topic_id tag_id],
      )
    end

    def find_or_create_tag(group, name)
      @tags[name] ||= begin
        tag = Tag.find_by_name(name) || create_tag(name)
        add_to_group(group, tag) if tag
        tag
      end
    end

    def create_tag(name)
      Tag.create!(name: name)
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      existing = Tag.find_by_name(name)
      if existing.nil?
        Rails.logger.warn("[DiscourseDatasets::TagManager] Cannot create tag #{name}: #{e.message}")
      end
      existing
    end

    def add_to_group(group, tag)
      tag_group = (@groups[group] ||= find_or_create_group(group))
      return if tag_group.nil?

      TagGroupMembership.insert_all(
        [
          {
            tag_group_id: tag_group.id,
            tag_id: tag.id,
            created_at: Time.current,
            updated_at: Time.current,
          },
        ],
        unique_by: %i[tag_group_id tag_id],
      )
    end

    def find_or_create_group(group)
      name = self.class.group_name(group)
      TagGroup.find_by(name: name) ||
        TagGroup.create!(name: name, one_per_topic: ONE_PER_TOPIC_GROUPS.include?(group))
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
      existing = TagGroup.find_by(name: name)
      if existing.nil?
        Rails.logger.warn(
          "[DiscourseDatasets::TagManager] Cannot create tag group #{name}: #{e.message}",
        )
      end
      existing
    end
  end
end
