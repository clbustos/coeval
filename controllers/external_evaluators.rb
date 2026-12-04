require 'securerandom'
require 'digest'

helpers do
  def load_external_evaluator_course(id)
    @external_course = Course[id]
    halt 404 unless @external_course
    halt 403 unless group_product_manager?(@external_course)
    @external_invitations = $db[:external_evaluator_invitations].where(course_id: @external_course[:id])
  end

  def external_invitation_scope(token)
    $db[:external_evaluator_invitations].where(token_digest: Digest::SHA256.hexdigest(token))
  end

  def external_invitation_account(email)
    User.where(Sequel.function(:lower, :email) => email).order(:id).first
  end

  def load_external_invitation(token)
    halt 404 unless token.match?(/\A[0-9a-f]{64}\z/)
    headers 'Cache-Control' => 'no-store', 'Referrer-Policy' => 'no-referrer'
    @invitation = external_invitation_scope(token).first
    halt 404 unless @invitation && @invitation[:expires_at] > Time.now
    @invited_course = Course[@invitation[:course_id]]
    @invitation_path = "/external-evaluator/invitation/#{token}"
    @existing_account = external_invitation_account(@invitation[:email])
    @signed_in_invitee = @existing_account && session['user'] && session['user_id'] == @existing_account[:id]
  end
end

get '/course/:id/external-evaluators' do |id|
  load_external_evaluator_course(id)
  @invitations = @external_invitations.order(:name, :id).all
  haml :'external_evaluators/manage', escape_html: true, layout_options: {escape_html: false}
end

post '/course/:id/external-evaluators' do |id|
  validate_group_product_token!
  load_external_evaluator_course(id)
  name = params['name'].to_s.strip
  email = params['email'].to_s.strip.downcase
  halt 422, 'Ingrese un nombre y un correo válidos.' unless
    name.size.between?(1, 255) && email.size <= 255 && email.match?(/\A[a-z0-9.!#$%&'*+\/=?^_`{|}~-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+\z/)

  token = SecureRandom.hex(32)
  invitation_id = $db.transaction do
    $db[:courses].where(id: @external_course[:id]).for_update.first
    previous = @external_invitations[email: email]
    halt 409, 'El evaluador ya aceptó la invitación.' if previous && previous[:user_id]
    now = Time.now
    if previous && previous[:expires_at] && previous[:expires_at] > now
      halt 409, 'Ya existe una invitación vigente para este correo.' if previous[:email_sent]
      halt 409, 'El envío de esta invitación está en curso.' if
        previous[:expires_at] > now + 7 * 86400 - 300
    end

    values = { name: name, token_digest: Digest::SHA256.hexdigest(token), expires_at: now + 7 * 86400,
               declined_at: nil, email_sent: false }
    if previous
      @external_invitations.where(id: previous[:id]).update(values)
      previous[:id]
    else
      @external_invitations.insert(values.merge(course_id: @external_course[:id], email: email))
    end
  end

  link = uri("/external-evaluator/invitation/#{token}")
  course_name = @external_course[:name].to_s.gsub(/[\r\n]/, ' ')
  sent = OutgoingEmail.new.send_email(email, "Invitación a evaluar productos en #{course_name}",
    "Hola, #{name}.\n\nTe invitamos a evaluar productos grupales del curso #{course_name}.\n" \
    "Puedes aceptar o rechazar la invitación en este enlace, válido durante siete días.\n\n#{link}\n")
  delivery = sent ? { email_sent: true } : { token_digest: nil, expires_at: nil }
  @external_invitations.where(id: invitation_id, token_digest: Digest::SHA256.hexdigest(token)).update(delivery)
  add_message(sent ? 'Invitación enviada.' : 'El correo no se pudo enviar. Puedes reintentar con el mismo correo.',
              sent ? :info : :error)
  redirect url("/course/#{id}/external-evaluators")
end

get '/external-evaluator/invitation/:token' do |token|
  load_external_invitation(token)
  session['return_to_external_invitation'] = @invitation_path if @existing_account && !session['user']
  haml :'external_evaluators/respond', layout: :layout_empty, escape_html: true, layout_options: {escape_html: false}
end

post '/external-evaluator/invitation/:token' do |token|
  validate_group_product_token!
  load_external_invitation(token)
  decision = params['decision']
  halt 422 unless %w[accept decline].include?(decision)
  $db.transaction do
    invitation = external_invitation_scope(token).for_update.first
    halt 404 unless invitation && invitation[:expires_at] > Time.now

    values = if decision == 'decline'
               { declined_at: Time.now, expires_at: nil, token_digest: nil }
             else
               account = external_invitation_account(invitation[:email])
               if account
                 halt 403 unless account[:active] && session['user'] && session['user_id'] == account[:id]
               else
                 halt 403 if session['user']
                 password = params['password'].to_s
                 halt 422, 'Use entre 12 y 128 caracteres y repita la contraseña.' unless
                   password.length.between?(12, 128) && password == password.strip && password == params['password_confirmation']
                 account = User.create(login: invitation[:email], email: invitation[:email], name: invitation[:name],
                   password: Digest::SHA1.hexdigest(password), active: true, role_id: 'external_evaluator',
                   language: 'es', institution_id: @invited_course[:institution_id])
               end
               { user_id: account[:id], accepted_at: Time.now, expires_at: nil, token_digest: nil }
             end
    external_invitation_scope(token).update(values)
  end
  session.delete('return_to_external_invitation')
  add_message(decision == 'accept' ? 'Invitación aceptada. Inicia sesión con tu cuenta para ver tus asignaciones.' : 'Invitación rechazada.')
  redirect url(session['user'] ? '/' : '/login')
rescue Sequel::UniqueConstraintViolation
  halt 409, 'La cuenta o la membresía ya existe. Inicia sesión con la cuenta invitada y abre el enlace nuevamente.'
end
