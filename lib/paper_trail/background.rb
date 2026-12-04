# frozen_string_literal: true

require "paper_trail/record_trail"
require "paper_trail/record_history"
require "paper_trail/version_concern"

module PaperTrail
  require_relative "background/config"
  require_relative "background/version"
  require_relative "background/job"
  require_relative "background/ordering"

  module Background
    # @api private
    # @return - The created version object, so that plugins can use it, e.g.
    # paper_trail-association_tracking
    def record_create
      return unless enabled?

      return super if @record.paper_trail_options[:async].blank?

      event = PaperTrail::Events::Create.new(@record, true)

      # Merge data from `Event` with data from PT-AT. We no longer use
      # `data_for_create` but PT-AT still does.
      data = event.data.merge(data_for_create)

      trigger_write(@record, with_created_at(data, use_updated_at: true), :create)
    end

    # `recording_order` is "after" or "before". See ModelConfig#on_destroy.
    #
    # @api private
    # @return - The created version object, so that plugins can use it, e.g.
    # paper_trail-association_tracking
    def record_destroy(recording_order)
      return unless enabled?
      return super if @record.paper_trail_options[:async].blank?
      return if @record.new_record?

      in_after_callback = recording_order == "after"

      event = PaperTrail::Events::Destroy.new(@record, in_after_callback)

      # Merge data from `Event` with data from PT-AT. We no longer use
      # `data_for_destroy` but PT-AT still does.
      data = event.data.merge(data_for_destroy)

      trigger_write(@record, with_created_at(data), :destroy)
    end

    # @api private
    # @return - The created version object, so that plugins can use it, e.g.
    # paper_trail-association_tracking
    def record_update(force:, in_after_callback:, is_touch:)
      return unless enabled?
      return super if Config.configuration.opt_in && @record.paper_trail_options[:async].blank?

      event = PaperTrail::Events::Update.new(@record, in_after_callback, is_touch, nil)

      return unless force || event.changed_notably?

      # Merge data from `Event` with data from PT-AT. We no longer use
      # `data_for_update_columns` but PT-AT still does.
      data = event.data.merge(data_for_update_columns)

      trigger_write(@record, with_created_at(data, use_updated_at: true), :update)
    end

    # @api private
    # @return - The created version object, so that plugins can use it, e.g.
    # paper_trail-association_tracking
    def record_update_columns(changes)
      return unless enabled?
      return super if Config.configuration.opt_in && @record.paper_trail_options[:async].blank?

      # `update_columns` skips dirty-tracking, so `changed_notably?` would
      # always be false here. Like PaperTrail, record the explicit `changes`.
      event = Events::Update.new(@record, false, false, changes)

      # Merge data from `Event` with data from PT-AT. We no longer use
      # `data_for_update_columns` but PT-AT still does.
      data = event.data.merge(data_for_update_columns)

      trigger_write(@record, with_created_at(data), :update)
    end

    # The version is written by a background job, so without an explicit
    # `created_at` it would be stamped with the time the job ran. Fix the
    # timestamp now, when the change happened, so ordering by `created_at`
    # reflects the order of changes and not the order of job execution.
    #
    # Mirrors PaperTrail: creates and updates use the record's `updated_at`
    # (unless `synchronize_version_creation_timestamp: false`); everything
    # else uses the current time.
    private def with_created_at(data, use_updated_at: false)
      return data if data[:created_at].present?

      synchronize = @record.paper_trail_options[:synchronize_version_creation_timestamp] != false
      timestamp = @record.updated_at if use_updated_at && synchronize && @record.respond_to?(:updated_at)

      data.merge(created_at: timestamp || Time.current)
    end

    # VersionJob.perform_later waits for the outermost transaction to commit on its own: ActiveJob defers
    # enqueues until after commit (Rails 7.2+, `enqueue_after_transaction_commit = :default` from
    # load_defaults 7.2, and adapters such as Sidekiq opt in). No extra after-commit wrapper is needed.
    private def trigger_write(record, data, event)
      VersionJob.perform_later(
        record.class.paper_trail.version_class.name,
        data,
        event
      )
    end
  end
end

PaperTrail::RecordTrail.prepend(PaperTrail::Background)
