require "spec"
require "../src/garnet-input"

describe "Garnet::Input vectors" do
  it "returns capped axis pairs as Vec2" do
    actions = Garnet::Input::Actions.new
    right = Garnet::Input::Control.new(:key, 12)
    up = Garnet::Input::Control.new(:key, 14)
    actions.bind_axis(:x, positive: [right])
    actions.bind_axis(:y, positive: [up])
    actions.bind_vector(:move, :x, :y)
    actions.button(right, true)
    actions.tick
    actions.vec2(:move).should eq(Garnet::Math::Vec2.new(1, 0))
    actions.button(up, true)
    actions.tick
    move = actions.vec2(:x, :y)
    move.length.should be_close(1_f32, 1e-6)
    x, y = actions.vector(:move)
    actions.vec2(:move).should eq(Garnet::Math::Vec2.new(x, y))
    actions.vec2(:unknown).should eq(Garnet::Math::Vec2.zero)
  end
end
