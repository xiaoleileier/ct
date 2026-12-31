// The home shortcuts and the form must agree on which details are still missing.
export function visiblePreChatFields(fields, user) {
  const known = user.identifier || user.has_email || user.has_phone_number;
  return fields.filter(({ name, enabled }) => {
    if (!enabled) return false;
    if (name === 'emailAddress') return !user.has_email;
    if (name === 'phoneNumber') return !user.has_phone_number;
    if (name === 'fullName') return !known;
    return true;
  });
}
