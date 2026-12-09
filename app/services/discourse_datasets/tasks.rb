# frozen_string_literal: true

module DiscourseDatasets
  # Task names come from upstream in English. Readers here search in Chinese
  # ("图像分类数据集"), so common tasks carry a translation, and the tasks a
  # dataset is really about are told apart from noise.
  module Tasks
    TRANSLATION_PAIR = /\ATranslation ([a-z]{2,3})-([a-z]{2,3})\z/

    # The translated label of a task in the current locale, or nil.
    def self.label(task)
      key = task.to_s.downcase.gsub(/[^a-z0-9]+/, "_").delete_prefix("_").delete_suffix("_")
      return if key.blank?

      label = I18n.t("discourse_datasets.tasks.#{key}", default: "")
      return label if label.present?

      pair = task.to_s.match(TRANSLATION_PAIR)
      I18n.t("discourse_datasets.render.translation_task", from: pair[1], to: pair[2]) if pair
    end

    # Papers with Code tags datasets loosely (MNIST lists Speech Recognition),
    # so tasks whose task page belongs to another theme are left out. Upstream
    # keeps the source order, which puts the main tasks first.
    def self.primary(data)
      off_theme =
        Array(data[:task_pages]).filter_map do |page|
          page[:name] if page[:main_theme].present? && page[:main_theme] != data[:theme]
        end
      Array(data[:tasks]) - off_theme
    end

    # Translated labels of the primary tasks, for titles, summaries and tags.
    def self.primary_labels(data, limit:)
      primary(data).filter_map { |task| label(task) }.uniq.first(limit)
    end
  end
end
