# The first place a sequence of names departs from the order expected of it, read as the index, the name the order
# expects there and the name found instead.
class RuboCop::Callbacksystems::ClassStructure::Divergence
  Move = Data.define(:name, :after)

  def initialize(names, from:)
    @names = names
    @order = from
  end

  def found?
    index.present?
  end

  def index
    @index ||= names.each_index.find { names[it] != order[it] } if comparable?
  end

  def expected
    order[index]
  end

  def move_later
    if index
      destination = order.index(actual)
      if destination > index.succ && order_after_move_to(destination) == order
        Move.new(actual, order[destination.pred])
      end
    end
  end

  def actual
    names[index]
  end

  private
    attr_reader :names, :order

    def comparable?
      names.size == order.size && names.tally == order.tally
    end

    def order_after_move_to(destination)
      moved = names.dup
      moved.insert(destination, moved.delete_at(index))
    end
end
