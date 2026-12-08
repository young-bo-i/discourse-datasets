# frozen_string_literal: true

module DiscourseDatasets
  # Renders a dataset's normalized record into the cooked HTML of its first
  # post.
  #
  # The output is written straight to `cooked`, past Discourse's sanitizer, so
  # every value from upstream must go through `h` and every upstream URL
  # through `safe_url`. Interpolated I18n strings are escaped after
  # interpolation; none of the templates contain markup.
  class PageRenderer
    # Bump when the markup changes in a way the stylesheet depends on;
    # Jobs::DiscourseDatasets::RerenderLayout then rewrites every dataset post.
    LAYOUT_VERSION = 3

    MAX_FIGURES = 8
    MAX_SCHEMA_FIELDS = 60
    MAX_SCHEMA_CLASSES = 12
    TINY_IMAGE = 64
    URL_PATTERN = %r{https?://[^\s<>"'`]+}
    TRAILING_PUNCTUATION = /[.,;:!?)\]}'"，。；：！？）】]+\z/

    def initialize(data, category: nil, uploads: {})
      @data = data.is_a?(Hash) ? data : {}
      @category = category
      @uploads = uploads || {}
    end

    # Upload rows for the images a record refers to, keyed by id, so callers
    # can render many records with one query each.
    def self.uploads_for(data)
      ids = Array(data[:images]).filter_map { |image| image[:upload_id] }
      ids.empty? ? {} : Upload.where(id: ids).index_by(&:id)
    end

    def render(outdated: false)
      parts = [
        (render_outdated_notice if outdated),
        render_crumbs,
        render_hero,
        render_figures,
        render_about,
        render_images,
        render_sample,
        render_schema,
        render_scale,
        render_tasks,
        render_paper,
        render_usage,
        render_extra,
        render_citation,
        render_related,
        render_footer,
      ]

      # The table of contents comes from the DiscoTOC theme component, which
      # only reads headings at the top level of a post or inside a `d-wrap`.
      %(<article class="ds-dataset d-wrap" data-dataset="#{h(@data[:slug])}">\n#{parts.compact.join("\n")}\n</article>)
    end

    # The post's raw: plain text that stands in for the page wherever raw is
    # shown (edit history, /raw, email digests).
    def render_plain_text
      [
        @data[:name],
        @data[:full_name],
        @data[:summary],
        theme_label,
        (count_text(:fig_rows, counts[:rows]) if counts[:rows]),
        page_url,
      ].compact_blank.join("\n\n")
    end

    def thumbnail_upload
      image = images.find { |entry| entry[:index] == @data[:thumbnail_index] } || images.first
      image && upload_for(image)
    end

    private

    def counts
      @data[:counts] || {}
    end

    def license
      @data[:license] || {}
    end

    def ids
      @data[:ids] || {}
    end

    def images
      Array(@data[:images])
    end

    def page_url
      safe_url(@data[:page_url])
    end

    def theme_label
      TagManager.theme_name(@data)
    end

    def upload_for(image)
      upload = @uploads[image[:upload_id]]
      upload if upload&.url.present?
    end

    def upload_src(upload)
      UrlHelper.cook_url(upload.url, secure: upload.secure?)
    end

    def tag_names
      @tag_names ||= TagManager.tag_names(@data)
    end

    def tag_href(name)
      encoded = UrlHelper.encode_component(name)
      if @category
        "#{Discourse.base_path}/tags#{@category.url}/#{encoded}"
      else
        "#{Discourse.base_path}/tag/#{encoded}"
      end
    end

    def t(key, **opts)
      I18n.t("discourse_datasets.render.#{key}", **opts)
    end

    # A plain String, not a SafeBuffer: appending markup to a SafeBuffer would
    # escape that markup again.
    def h(text)
      return "" if text.nil?
      String.new(ERB::Util.html_escape(text.to_s))
    end

    def safe_url(value)
      return if !value.is_a?(String)

      uri = URI.parse(value.strip)
      value.strip if %w[http https].include?(uri.scheme&.downcase) && uri.host.present?
    rescue URI::InvalidURIError
      nil
    end

    def host_label(url)
      URI.parse(url.to_s).host.to_s.delete_prefix("www.").presence || url.to_s
    rescue URI::InvalidURIError
      url.to_s
    end

    def fmt(number)
      NumberFormat.delimited(number)
    end

    def bytes(value)
      NumberFormat.size(value)
    end

    def count_text(key, value)
      "#{t(key)} #{fmt(value)}"
    end

    def chip(inner_html, modifier = nil)
      css = ["ds-chip", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<span class="#{css}">#{inner_html}</span>)
    end

    def tag_chip(group, name, label, modifier = nil)
      inner = h(label)
      tag = tag_names[group]&.find { |candidate| candidate == TagManager.clean(name) }
      inner = %(<a class="ds-chip__link" href="#{h(tag_href(tag))}">#{inner}</a>) if tag
      chip(inner, modifier)
    end

    def external_link(href, label, modifier = nil)
      href = safe_url(href)
      return if href.nil?

      css = ["ds-link", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<a class="#{css}" href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(label)}</a>)
    end

    def section(key, body, note: nil)
      return if body.blank?

      title = %(<h2 class="ds-section__title">#{h(t("section_#{key}"))}</h2>)
      note_html = note.present? ? %(<p class="ds-section__note">#{h(note)}</p>) : ""
      <<~HTML
        <section class="ds-section --#{key.to_s.tr("_", "-")}">
        #{title}#{note_html}
        #{body}
        </section>
      HTML
    end

    def dl(items)
      rows =
        items.filter_map do |label, value_html|
          %(<div><dt>#{h(label)}</dt><dd>#{value_html}</dd></div>) if value_html.present?
        end
      rows.empty? ? "" : %(<dl class="ds-dl">#{rows.join}</dl>)
    end

    def table(headers, rows, modifier = nil)
      return "" if rows.empty?

      head = headers.map { |header| %(<th scope="col">#{h(header)}</th>) }.join
      body = rows.map { |cells| "<tr>#{cells.map { |cell| "<td>#{cell}</td>" }.join}</tr>" }.join
      css = ["ds-table", ("--#{modifier}" if modifier)].compact.join(" ")
      %(<div class="ds-table-wrap"><table class="#{css}"><thead><tr>#{head}</tr></thead><tbody>#{body}</tbody></table></div>)
    end

    # Escapes prose and turns the http(s) URLs in it into links.
    def linkify(text)
      result = +""
      position = 0
      text
        .to_s
        .scan(URL_PATTERN) do
          match = Regexp.last_match
          url = match[0].sub(TRAILING_PUNCTUATION, "")
          result << h(text[position...match.begin(0)])
          href = safe_url(url)
          result << (
            if href
              %(<a href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{h(url)}</a>)
            else
              h(url)
            end
          )
          position = match.begin(0) + url.length
        end
      result << h(text.to_s[position..])
    end

    def paragraphs(text)
      text
        .to_s
        .split(/\n{2,}/)
        .map(&:strip)
        .reject(&:empty?)
        .map do |paragraph|
          "<p>#{paragraph.split("\n").map { |line| linkify(line) }.join("<br>")}</p>"
        end
        .join
    end

    def render_outdated_notice
      %(<div class="ds-notice --outdated" role="alert">#{h(t("outdated_notice"))}</div>)
    end

    def render_crumbs
      items = []
      items << %(<a href="#{h(@category.url)}">#{h(@category.name)}</a>) if @category
      theme = theme_label
      theme_tag = tag_names[:theme]&.first
      if theme_tag
        items << %(<a href="#{h(tag_href(theme_tag))}">#{h(theme)}</a>)
      elsif theme.present?
        items << %(<span>#{h(theme)}</span>)
      end
      return if items.empty?

      separator = %(<span class="ds-crumbs__sep" aria-hidden="true">›</span>)
      %(<nav class="ds-crumbs" aria-label="#{h(t("crumbs_label"))}">#{items.join(separator)}</nav>)
    end

    def render_hero
      name = @data[:name].to_s
      eyebrow = [
        theme_label,
        t("sources.#{@data[:source]}", default: @data[:source].to_s).presence,
        @data[:introduced_year],
      ]
      eyebrow = eyebrow.compact_blank.map { |value| h(value) }

      <<~HTML
        <header class="ds-hero">
        #{render_hero_media(name)}
        <div class="ds-hero__body">
        #{%(<p class="ds-hero__eyebrow">#{eyebrow.join(" · ")}</p>) if eyebrow.any?}
        <p class="ds-hero__title" role="heading" aria-level="2">#{h(name)}</p>
        #{%(<p class="ds-hero__alt" lang="en">#{h(@data[:full_name])}</p>) if @data[:full_name].present?}
        #{%(<p class="ds-hero__summary" lang="en">#{h(@data[:summary])}</p>) if @data[:summary].present?}
        #{render_hero_badges}
        #{render_hero_links}
        </div>
        </header>
      HTML
    end

    def render_hero_media(name)
      upload = thumbnail_upload
      if upload
        image = images.find { |entry| entry[:upload_id] == upload.id } || {}
        tiny = [image[:width].to_i, image[:height].to_i].max.between?(1, TINY_IMAGE)
        %(<div class="ds-hero__media#{" --tiny" if tiny}"><img class="ds-hero__image" src="#{h(upload_src(upload))}" alt="#{h(t("image_alt", name: name, index: 1))}"#{dimensions(image)} loading="lazy"></div>)
      else
        initials = name.scan(/[[:alnum:]]/).first(3).join.upcase
        %(<div class="ds-hero__media --mark" aria-hidden="true"><span class="ds-hero__mark">#{h(initials)}</span></div>)
      end
    end

    def dimensions(image)
      return "" if image[:width].to_i <= 0 || image[:height].to_i <= 0
      %( width="#{image[:width].to_i}" height="#{image[:height].to_i}")
    end

    def render_hero_badges
      badges = []
      group = license[:group] || "unknown"
      license_label = t("license_groups.#{group}")
      badges << tag_chip(
        :license,
        I18n.t("discourse_datasets.tags.license.#{group}"),
        license_label,
        "license-#{group}",
      )
      if license[:name].present? || license[:id].present?
        name = license[:id].presence || license[:name]
        label = h(t("license_name", name: name))
        href = safe_url(license[:url])
        badges << chip(
          (
            if href
              %(<a class="ds-chip__link" href="#{h(href)}" target="_blank" rel="noopener nofollow ugc">#{label}</a>)
            else
              label
            end
          ),
        )
      end
      badges << chip(h(t("samples_allowed")), "samples") if @data[:samples_allowed]
      Array(@data[:modalities]).each do |modality|
        badges << tag_chip(
          :modality,
          TagManager.modality_label(modality),
          TagManager.modality_label(modality),
          "modality",
        )
      end
      Array(@data[:languages]).first(6).each { |language| badges << chip(h(language), "language") }

      %(<div class="ds-hero__badges">#{badges.join}</div>)
    end

    def render_hero_links
      links = Array(@data[:links]).index_by { |link| link[:kind] }
      items = []
      items << external_link(
        links.dig("homepage", :url) || @data[:homepage],
        t("link_homepage"),
        "primary",
      )
      items << external_link(links.dig("paper", :url), t("link_paper"))
      items << external_link(links.dig("huggingface", :url), "Hugging Face")
      items << external_link(links.dig("openml", :url), "OpenML")
      items << external_link(links.dig("aws", :url), t("link_aws"))
      items = items.compact
      return if items.empty?

      %(<div class="ds-hero__links">#{items.join}</div>)
    end

    def render_figures
      scale = @data[:scale] || {}
      paper = @data[:paper] || {}
      tiles = []
      tiles << figure(fmt(counts[:rows] || scale[:rows]), t("fig_rows"), split_note(scale))
      tiles << figure(bytes(counts[:bytes] || scale[:bytes]), t("fig_bytes"), download_note(scale))
      tiles << figure(fmt(counts[:classes] || scale[:classes]), t("fig_classes"))
      tiles << figure(fmt(scale[:features]), t("fig_features"))
      tiles << figure(fmt(scale[:columns]), t("fig_columns")) if scale[:features].nil?
      tiles << figure(fmt(counts[:num_papers]), t("fig_papers"))
      tiles << figure(fmt(counts[:citation_count] || paper[:cited_by_count]), t("fig_citations"))
      tiles << figure(fmt(counts[:hf_downloads]), t("fig_downloads"))
      tiles << figure(fmt(counts[:hf_likes]), t("fig_likes"))
      tiles = tiles.compact.first(MAX_FIGURES)
      return if tiles.empty?

      %(<section class="ds-figures" aria-label="#{h(t("figures_label"))}">#{tiles.join}</section>)
    end

    def figure(value, label, note = nil)
      return if value.blank?

      note_html = note.present? ? %(<span class="ds-figure__note">#{h(note)}</span>) : ""
      %(<div class="ds-figure"><span class="ds-figure__value">#{h(value)}</span><span class="ds-figure__label">#{h(label)}</span>#{note_html}</div>)
    end

    def split_note(scale)
      splits = Array(scale[:splits]).select { |split| split[:rows] }
      return if splits.empty? || splits.size > 4

      splits.map { |split| "#{split[:name]} #{fmt(split[:rows])}" }.join(" · ")
    end

    def download_note(scale)
      t("download_size", size: bytes(scale[:download_bytes])) if scale[:download_bytes]
    end

    # The summary is already in the hero, so a record without a description
    # gets no section rather than the same sentence twice.
    def render_about
      return if @data[:description].blank?

      body = %(<div class="ds-prose" lang="en">#{paragraphs(@data[:description])}</div>)
      note = @data[:description_source] == "huggingface" ? t("about_hf_note") : t("about_note")
      section(:about, body, note: note)
    end

    def render_images
      items =
        images.filter_map do |image|
          upload = upload_for(image)
          next if upload.nil?

          tiny = [image[:width].to_i, image[:height].to_i].max.between?(1, TINY_IMAGE)
          alt = t("image_alt", name: @data[:name], index: image[:index] + 1)
          %(<figure class="ds-gallery__item#{" --tiny" if tiny}"><img src="#{h(upload_src(upload))}" alt="#{h(alt)}"#{dimensions(image)} loading="lazy"><figcaption>##{image[:index] + 1}</figcaption></figure>)
        end
      return if items.empty?

      section(:images, %(<div class="ds-gallery">#{items.join}</div>))
    end

    def render_sample
      sample = @data[:sample]
      return if sample.blank?

      rows = Array(sample[:rows]).map { |row| Array(row).map { |cell| sample_cell(cell) } }
      count = rows.size
      note =
        (
          if sample[:split].present?
            t("sample_note", split: sample[:split], count: count)
          else
            t("sample_note_head", count: count)
          end
        )
      section(:sample, table(Array(sample[:columns]), rows, "sample"), note: note)
    end

    def sample_cell(cell)
      case cell
      when nil
        %(<span class="ds-muted">null</span>)
      when true, false
        %(<code>#{cell}</code>)
      when Numeric
        h(cell)
      when Hash
        if cell.key?(:image)
          image = images.find { |entry| entry[:index] == cell[:image].to_i }
          upload = image && upload_for(image)
          if upload
            %(<img class="ds-sample__image" src="#{h(upload_src(upload))}" alt="#{h(t("image_alt", name: @data[:name], index: cell[:image].to_i + 1))}"#{dimensions(image)} loading="lazy">)
          else
            %(<span class="ds-muted">#{h(t("media_not_copied", kind: t("media.image")))}</span>)
          end
        else
          %(<span class="ds-muted">#{h(t("media_not_copied", kind: t("media.#{cell[:media]}", default: cell[:media].to_s)))}</span>)
        end
      else
        %(<span class="ds-sample__text">#{h(cell)}</span>)
      end
    end

    def render_schema
      fields = Array(@data[:schema])
      return if fields.empty?

      rows =
        fields
          .first(MAX_SCHEMA_FIELDS)
          .map do |field|
            name = %(<code>#{h(field[:name])}</code>)
            name += " #{chip(h(t("schema_target")), "target")}" if field[:target]
            details = []
            if field[:classes].present?
              shown =
                field[:classes]
                  .first(MAX_SCHEMA_CLASSES)
                  .map { |value| chip(h(value), "class") }
                  .join
              total = [field[:num_classes].to_i, field[:classes].size].max
              more =
                (
                  if total > MAX_SCHEMA_CLASSES
                    %( <span class="ds-muted">#{h(t("more_count", count: total))}</span>)
                  else
                    ""
                  end
                )
              details << %(<span class="ds-chips">#{shown}</span>#{more})
            elsif field[:num_classes]
              details << h(t("classes_count", count: field[:num_classes]))
            end
            if field[:fields].present?
              details << h(t("schema_fields", fields: field[:fields].join(", ")))
            end
            if field[:languages].present?
              details << h(t("schema_languages", languages: field[:languages].join(", ")))
            end

            [name, %(<code>#{h(field[:type])}</code>), details.join("<br>")]
          end

      note =
        (
          if fields.size > MAX_SCHEMA_FIELDS
            t("schema_truncated", shown: MAX_SCHEMA_FIELDS, total: fields.size)
          else
            nil
          end
        )
      section(
        :schema,
        table([t("schema_name"), t("schema_type"), t("schema_details")], rows, "schema"),
        note: note,
      )
    end

    def render_scale
      scale = @data[:scale]
      return if scale.blank?

      items = [
        [t("scale_source"), h(t("scale_sources.#{scale[:source]}", default: scale[:source].to_s))],
        [t("scale_config"), scale[:config] && %(<code>#{h(scale[:config])}</code>)],
        [t("fig_rows"), h(fmt(scale[:rows]))],
        [t("fig_bytes"), h(bytes(scale[:bytes]))],
        [t("scale_download_bytes"), h(bytes(scale[:download_bytes]))],
        [t("fig_columns"), h(fmt(scale[:columns]))],
        [t("fig_features"), h(fmt(scale[:features]))],
        [t("fig_classes"), h(fmt(scale[:classes]))],
        [t("scale_missing"), h(fmt(scale[:missing_values]))],
      ]

      split_rows =
        Array(scale[:splits]).map do |split|
          rows =
            if split[:rows] && split[:estimated_rows]
              "#{fmt(split[:rows])} #{h(t("estimated", count: fmt(split[:estimated_rows])))}"
            else
              h(fmt(split[:rows]) || "—")
            end
          [%(<code>#{h(split[:name])}</code>), rows, h(bytes(split[:bytes]) || "—")]
        end

      body = dl(items)
      body += table([t("split_name"), t("fig_rows"), t("fig_bytes")], split_rows, "splits")
      if scale[:uncounted_splits].present?
        body +=
          %(<p class="ds-muted">#{h(t("scale_uncounted", splits: scale[:uncounted_splits].join(", ")))}</p>)
      end
      body += %(<p class="ds-muted">#{h(t("scale_partial"))}</p>) if scale[:partial]

      section(:scale, body)
    end

    def render_tasks
      tasks = Array(@data[:tasks])
      return if tasks.empty?

      with_pages = Array(@data[:task_pages]).map { |page| page[:name] }.to_set
      chips =
        tasks.map do |task|
          with_pages.include?(task) ? chip(h(task), "task-main") : chip(h(task), "task")
        end
      section(:tasks, %(<div class="ds-chips" lang="en">#{chips.join}</div>), note: t("tasks_note"))
    end

    def render_paper
      paper = @data[:paper]
      return if paper.blank?

      authors = Array(paper[:authors])
      author_text = authors.join(", ")
      if paper[:author_count].to_i > authors.size
        author_text = t("authors_more", authors: author_text, count: paper[:author_count])
      end
      venue = [paper[:venue], paper[:year]].compact_blank.join(" · ")

      links = []
      links << external_link("https://doi.org/#{paper[:doi]}", "DOI #{paper[:doi]}") if paper[:doi]
      if paper[:openalex_id]
        links << external_link("https://openalex.org/#{paper[:openalex_id]}", "OpenAlex")
      end

      body = +%(<div class="ds-paper">)
      body << %(<p class="ds-paper__title" lang="en">#{h(paper[:title])}</p>)
      if author_text.present?
        body << %(<p class="ds-paper__authors" lang="en">#{h(author_text)}</p>)
      end
      body << %(<p class="ds-paper__venue" lang="en">#{h(venue)}</p>) if venue.present?
      if paper[:cited_by_count]
        body << %(<p class="ds-paper__cited">#{h(t("cited_by", count: fmt(paper[:cited_by_count])))}</p>)
      end
      body << %(<div class="ds-paper__links">#{links.compact.join}</div>) if links.compact.any?
      body << "</div>"
      body << citation_chart(Array(paper[:counts_by_year]))

      section(:paper, body)
    end

    def citation_chart(points)
      return "" if points.size < 2

      peak = points.map { |point| point[:count].to_i }.max
      return "" if peak <= 0

      label = t("chart_label", from: points.first[:year], to: points.last[:year])
      bars =
        points.map do |point|
          height = (point[:count].to_i * 100.0 / peak).round(1)
          title = "#{point[:year]}: #{fmt(point[:count])}"
          %(<div class="ds-chart__bar" style="--ds-bar: #{height}%" title="#{h(title)}"><span class="ds-chart__fill"></span><span class="ds-chart__year">#{h(point[:year].to_s[-2..])}</span></div>)
        end
      %(<div class="ds-chart" role="img" aria-label="#{h(label)}"><p class="ds-chart__label">#{h(label)}</p><div class="ds-chart__bars">#{bars.join}</div></div>)
    end

    def render_usage
      blocks = []
      hf_repo = ids[:hf_repo]
      if hf_repo
        code = "from datasets import load_dataset\n\nds = load_dataset(#{hf_repo.to_json})"
        blocks << %(<p>#{h(t("usage_hf"))}</p><pre><code class="lang-python">#{h(code)}</code></pre>)
        if @data.dig(:extra, :hf_gated)
          blocks << %(<p class="ds-muted">#{h(t("usage_hf_gated"))}</p>)
        end
      end
      if ids[:openml_id]
        code = "import openml\n\ndataset = openml.datasets.get_dataset(#{ids[:openml_id].to_i})"
        blocks << %(<p>#{h(t("usage_openml"))}</p><pre><code class="lang-python">#{h(code)}</code></pre>)
      end

      loaders =
        Array(@data[:loaders]).filter_map do |loader|
          link = external_link(loader[:url], host_label(loader[:url]))
          next if link.nil?

          frameworks =
            Array(loader[:frameworks]).map { |framework| chip(h(framework), "framework") }.join
          repo = external_link(loader[:repo], t("loader_repo"), "quiet")
          %(<li class="ds-loaders__item">#{link}<span class="ds-chips">#{frameworks}</span>#{repo}</li>)
        end
      if loaders.any?
        blocks << %(<p>#{h(t("loaders_intro"))}</p><ul class="ds-loaders">#{loaders.join}</ul>)
      end
      return if blocks.empty?

      section(:usage, blocks.join)
    end

    def render_extra
      extra = @data[:extra] || {}
      body = +""

      if (aws = extra[:aws]).present?
        body << dl(
          [
            [t("aws_managed_by"), h(aws[:managed_by])],
            [t("aws_update_frequency"), h(aws[:update_frequency])],
            [t("aws_publications"), h(fmt(aws[:publications]))],
          ],
        )
        if aws[:tags].present?
          body << %(<p class="ds-extra__label">#{h(t("aws_tags"))}</p><div class="ds-chips">#{aws[:tags].map { |tag| chip(h(tag)) }.join}</div>)
        end
        resources =
          Array(aws[:resources]).map do |resource|
            [
              h(resource[:description]),
              %(<code>#{h(resource[:arn])}</code>),
              h(resource[:region]),
              h(resource[:type]),
            ]
          end
        body << table(
          [t("aws_resource"), "ARN", t("aws_region"), t("aws_type")],
          resources,
          "resources",
        )
        if aws[:tutorials].present?
          items = aws[:tutorials].map { |tutorial| "<li>#{h(tutorial)}</li>" }.join
          body << %(<p class="ds-extra__label">#{h(t("aws_tutorials"))}</p><ul class="ds-list" lang="en">#{items}</ul>)
        end
      end

      if extra[:variants].present?
        body << %(<p class="ds-extra__label">#{h(t("variants"))}</p><div class="ds-chips" lang="en">#{extra[:variants].map { |variant| chip(h(variant)) }.join}</div>)
      end
      if extra[:hf_configs].present?
        body << %(<p class="ds-extra__label">#{h(t("hf_configs"))}</p><div class="ds-chips">#{extra[:hf_configs].map { |config| chip(%(<code>#{h(config)}</code>)) }.join}</div>)
      end

      section(:extra, body)
    end

    def render_citation
      return if @data[:bibtex].blank?
      section(
        :citation,
        %(<pre class="ds-bibtex"><code class="lang-nohighlight">#{h(@data[:bibtex])}</code></pre>),
      )
    end

    def render_related
      cards =
        Array(@data[:related]).map do |related|
          meta =
            [
              related[:introduced_year],
              (t("papers_count", count: fmt(related[:num_papers])) if related[:num_papers]),
              (t("rows_count", count: fmt(related[:rows])) if related[:rows]),
            ].compact_blank.map { |value| h(value) }.join(" · ")
          <<~HTML.strip
            <a class="ds-related__card" href="#{h("#{Discourse.base_path}/datasets/#{related[:slug]}")}">
            <span class="ds-related__name">#{h(related[:name])}</span>
            #{%(<span class="ds-related__meta">#{meta}</span>) if meta.present?}
            #{%(<span class="ds-related__summary" lang="en">#{h(related[:summary].to_s.truncate(140))}</span>) if related[:summary].present?}
            </a>
          HTML
        end
      return if cards.empty?

      section(:related, %(<div class="ds-related">#{cards.join}</div>))
    end

    def render_footer
      parts = []
      if page_url
        site = host_label(page_url)
        parts << %(#{h(t("footer_source", site: site))} <a href="#{h(page_url)}" target="_blank" rel="noopener">#{h(t("footer_view"))}</a>)
      end
      source = t("sources.#{@data[:source]}", default: "")
      parts << h(t("footer_origin", source: source)) if source.present?
      parts << h(t("footer_collected", date: @data[:collected_at])) if @data[:collected_at]
      return if parts.empty?

      %(<footer class="ds-footer"><p>#{parts.join(" · ")}</p></footer>)
    end
  end
end
