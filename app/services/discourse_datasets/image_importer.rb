# frozen_string_literal: true

module DiscourseDatasets
  # Copies a dataset's sample images into local uploads. Upstream only serves
  # image bytes through the API (its site blocks script clients), so pages
  # cannot hot-link them. Uploads are deduplicated by content, so importing
  # the same image again returns the same upload and the stored JSON stays put.
  class ImageImporter
    EXTENSIONS = { "image/jpeg" => "jpg", "image/png" => "png", "image/webp" => "webp" }.freeze

    def self.enabled?
      SiteSetting.discourse_datasets_import_images
    end

    # `images` are the normalized image refs; `blobs` maps an image index to
    # the ApiClient::Image fetched for it. Returns the refs with `upload_id`
    # added to every image that imported.
    def self.attach(slug, images, blobs, user: Discourse.system_user)
      images.map do |image|
        blob = blobs[image[:index]]
        upload = blob && create_upload(slug, image[:index], blob, user)
        upload ? image.merge(upload_id: upload.id) : image
      end
    end

    def self.create_upload(slug, index, blob, user)
      extension = EXTENSIONS[blob.mime]
      return if extension.nil?

      filename = "#{slug}-#{index}.#{extension}"
      Tempfile.create(["discourse-datasets-", ".#{extension}"], binmode: true) do |file|
        file.write(blob.bytes)
        file.rewind

        upload = UploadCreator.new(file, filename).create_for(user.id)
        if upload.persisted?
          upload
        else
          Rails.logger.warn(
            "[DiscourseDatasets::ImageImporter] #{filename} was rejected: " \
              "#{upload.errors.full_messages.join(", ")}",
          )
          nil
        end
      end
    rescue StandardError => e
      Rails.logger.warn(
        "[DiscourseDatasets::ImageImporter] #{slug} image #{index} failed: #{e.class}: #{e.message}",
      )
      nil
    end
    private_class_method :create_upload
  end
end
