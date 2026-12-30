# Apply local overrides after the upstream translations, including Devise.
Rails.application.config.after_initialize do
  I18n.load_path += [Rails.root.join('config/locale_supplement/en.yml').to_s]
end
