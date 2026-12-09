# frozen_string_literal: true

module DiscourseDatasets
  # One upstream dataset and the topic that mirrors it. `data` is the
  # normalized record the page is rendered from; the topic's cooked HTML is
  # always derived from it, so a re-render never needs the upstream API.
  class Dataset < ActiveRecord::Base
    self.table_name = "discourse_datasets_datasets"

    # Upstream rejects anything else with a 404, so it is never worth a request.
    SLUG_FORMAT = /\A[a-z0-9][a-z0-9-]{0,127}\z/

    belongs_to :topic, optional: true

    validates :slug, presence: true, format: { with: SLUG_FORMAT }

    scope :outdated, -> { where.not(outdated_at: nil) }
    scope :with_topic, -> { where.not(topic_id: nil) }

    def self.category
      category_id = SiteSetting.discourse_datasets_category_id.to_i
      Category.find_by(id: category_id) if category_id.positive?
    end

    # The dataset behind a live topic of the dataset category, or nil.
    def self.for_topic_id(topic_id)
      category_id = SiteSetting.discourse_datasets_category_id.to_i
      return if category_id.zero? || topic_id.blank?

      joins(:topic).find_by(
        topic_id: topic_id,
        topics: {
          category_id: category_id,
          deleted_at: nil,
        },
      )
    end

    def self.topic_id_from_url(url)
      path =
        begin
          URI.parse(url.to_s).path
        rescue URI::InvalidURIError
          nil
        end
      path.to_s[%r{\A#{Regexp.escape(Discourse.base_path)}/t/[^/]+/(\d+)}, 1]&.to_i
    end

    # Names that already say what they are keep their title as is.
    DATASET_WORD = /(data ?sets?|corpus|corpora|数据集)\s*\z/i
    MAX_TITLE_NAME = 240

    # "MNIST 数据集": the word readers search with goes into the topic title,
    # which is the page's h1 and its title in lists.
    def self.topic_title(name)
      name = name.to_s.truncate(MAX_TITLE_NAME)
      return name if name.match?(DATASET_WORD)

      I18n.with_locale(SiteSetting.default_locale) do
        I18n.t("discourse_datasets.render.topic_title", name: name)
      end
    end

    # Core stores topic excerpts as HTML and renders them unescaped, while the
    # summary is plain text built from upstream values.
    def self.excerpt_html(summary)
      ERB::Util.html_escape(summary.to_s).to_s
    end

    def outdated?
      outdated_at.present?
    end

    def normalized_data
      (data || {}).deep_symbolize_keys
    end
  end
end
