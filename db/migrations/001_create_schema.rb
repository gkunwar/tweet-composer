Sequel.migration do
  change do
    create_table(:users) do
      String :id, primary_key: true, size: 36
      String :email, null: false, unique: true
      String :name
      String :google_sub, unique: true
      String :timezone, null: false, default: "UTC"
      String :voice_profile, text: true
      TrueClass :notify_failures, null: false, default: true
      TrueClass :notify_digest, null: false, default: false
      TrueClass :onboarded, null: false, default: false
      DateTime :created_at, null: false
    end

    create_table(:login_tokens) do
      primary_key :id
      String :email, null: false
      String :token_digest, null: false, unique: true
      DateTime :expires_at, null: false
      DateTime :used_at
      DateTime :created_at, null: false
    end

    create_table(:x_accounts) do
      String :id, primary_key: true, size: 36
      foreign_key :user_id, :users, type: String, null: false, unique: true, on_delete: :cascade
      String :x_user_id, null: false
      String :handle, null: false
      String :avatar_url
      String :access_token_enc, text: true, null: false
      String :refresh_token_enc, text: true
      DateTime :token_expires_at
      String :status, null: false, default: "connected"
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
    end

    create_table(:media) do
      String :id, primary_key: true, size: 36
      foreign_key :user_id, :users, type: String, null: false, on_delete: :cascade
      String :storage_path, null: false
      String :mime_type, null: false
      Integer :size_bytes, null: false
      Integer :width
      Integer :height
      DateTime :created_at, null: false
    end

    create_table(:posts) do
      String :id, primary_key: true, size: 36
      foreign_key :user_id, :users, type: String, null: false, on_delete: :cascade
      String :text, text: true, null: false
      String :mood
      String :angle
      foreign_key :media_id, :media, type: String, on_delete: :set_null
      String :status, null: false, default: "draft"
      DateTime :scheduled_at
      DateTime :posted_at
      String :x_post_id
      Integer :attempts, null: false, default: 0
      String :last_error, text: true
      DateTime :next_attempt_at
      # Set when an attempt ended without a clear answer from X (timeout, 5xx,
      # crash mid-publish). The next attempt checks X before posting again.
      TrueClass :needs_dedupe_check, null: false, default: false
      DateTime :created_at, null: false
      DateTime :updated_at, null: false
      index [:status, :scheduled_at]
      index [:user_id, :status]
    end

    create_table(:generations) do
      primary_key :id
      foreign_key :user_id, :users, type: String, null: false, on_delete: :cascade
      String :kind, null: false
      Integer :input_chars, null: false, default: 0
      TrueClass :had_image, null: false, default: false
      String :model
      Integer :latency_ms
      DateTime :created_at, null: false
      index [:user_id, :kind, :created_at]
    end

    create_table(:publish_attempts) do
      primary_key :id
      String :post_id, null: false
      String :user_id, null: false
      Integer :attempt, null: false
      String :outcome, null: false
      Integer :x_status
      String :detail, text: true
      DateTime :created_at, null: false
      index :created_at
    end
  end
end
