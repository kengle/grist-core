---
# Authelia as the forward-auth portal for this deployment.
# Placeholders are filled by init.sh.
theme: 'auto'
server:
  # Mounted under a path; Caddy keeps the /authelia prefix when proxying.
  address: 'tcp://0.0.0.0:9091/authelia'

log:
  level: 'info'

totp:
  issuer: 'grist'

identity_validation:
  reset_password:
    jwt_secret: '__JWT_SECRET__'

authentication_backend:
  # Rollback to the file backend by restoring the block below and commenting out the ldap one.
  # file:
  #   path: '/config/users_database.yml'
  #   password:
  #     algorithm: 'argon2'
  ldap:
    implementation: 'custom'
    address: 'ldap://lldap:3890'
    start_tls: false
    base_dn: '__BASE_DN__'
    additional_users_dn: 'ou=people'
    users_filter: '(&({username_attribute}={input})(objectClass=person))'
    additional_groups_dn: 'ou=groups'
    groups_filter: '(&(member={dn})(objectClass=groupOfNames))'
    group_search_mode: 'filter'
    user: 'uid=svc-authelia,ou=people,__BASE_DN__'
    password: 'from-env'          # AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD
    attributes:
      username: 'uid'
      display_name: 'cn'
      mail: 'mail'
      member_of: 'memberOf'

access_control:
  default_policy: 'one_factor'

session:
  name: 'grist_session'
  secret: '__SESSION_SECRET__'
  expiration: '1h'
  cookies:
    - domain: '__GRIST_HOST__'
      authelia_url: '__PUBLIC_URL__/authelia'
      default_redirection_url: '__PUBLIC_URL__'

storage:
  encryption_key: '__STORAGE_KEY__'
  local:
    path: '/config/db.sqlite3'

notifier:
  filesystem:
    filename: '/config/notifications.txt'
