# rbs_inline: enabled

class ChatRoomsController < ApplicationController
  # @rbs () -> void
  def show
    @room = current_room
  end

  # @rbs () -> void
  def join
    current_room.sync(authorization_context: self).join(
      user_id: current_user.id.to_s
    )
    redirect_to chat_room_path(params[:id])
  end

  # @rbs () -> void
  def leave
    current_room.sync(authorization_context: self).leave(
      user_id: current_user.id.to_s
    )
    redirect_to chat_room_path(params[:id])
  end

  # @rbs () -> void
  def create_message
    current_room.sync(authorization_context: self).send_message(
      message_id: SecureRandom.uuid,
      user_id: current_user.id.to_s,
      body: params.require(:body)
    )
    redirect_to chat_room_path(params[:id])
  end

  private

  # @rbs () -> SolidObjects::Reference
  def current_room
    ChatRoomActor.ref(params.require(:id))
  end
end
