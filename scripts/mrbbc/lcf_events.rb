event_bytes = "\x65\x02\x02\x82\xa0\x04\x88\x80\x80\x80\x00\x8f\xff\xff\xff\x7f\x00\x87\xff\xff\xff\x7f" \
              "\x00\x00\x00\x00\x81\x4a\x01\x00\x01\x81\x00"
events = LCF::EventList.new(event_bytes)
raise 'LCF event list size' unless events.size == 3 && !events.empty?
raise 'LCF event indexed fields' unless events.code_at(0) == 101 && events.indent_at(0) == 2
raise 'LCF event seek' unless events.seek(0, 1, [201, 202]) == 2 && events.seek(1, 2, [101]) == 3 && events.seek(3, 1, [202]) == 3
first = events[0]
raise 'LCF event field reflection' unless first.respond_to?(:string) && first.respond_to?(:parameters)
raise 'StringIO field reflection' unless StringIO.new('').respond_to?(:string)
raise 'LCF event CP932 string' unless first.string == "\xe3\x81\x82"
raise 'LCF event signed parameters' unless first.parameters == [-2147483648, -1, 0, 2147483647]
raise 'LCF event scalar parameter' unless first.param(0) == -2147483648 && first.param(-1) == 2147483647
raise 'LCF event absent parameter' unless first.param(4) == 0 && first.param(-5) == 0
raise 'LCF event parameter count' unless first.param_count == 4 && events.param_count_at(1) == 0
params = first.parameters
params[0] = 7
raise 'LCF event parameter isolation' unless first.param(0) == -2147483648
raise 'LCF event negative indexing' unless events[-1].code == 202 && events[-3].code == 101
raise 'LCF event bounds' unless events[-4].nil? && events[3].nil?
raise 'LCF event flyweight reads' if events[0].equal?(events[0])
seen = []
raise 'LCF event iteration identity' unless events.each { |command| seen << [command.code, command.indent] }.equal?(events)
raise 'LCF event iteration fields' unless seen == [[101, 2], [0, 0], [202, 1]]
raise 'LCF event iteration break' unless events.each { break 42 } == 42
raise 'LCF event list identity' unless LCF::EventList.of(events).equal?(events)
raise 'LCF event encoded list' unless LCF.encode_event_commands(events) == event_bytes
raise 'LCF event byte round trip' unless LCF.encode_event_commands(LCF.parse_event_commands(event_bytes)) == event_bytes
raise 'LCF event cache forward read' unless events.command(0).code == 101 && events.command(2).code == 202
cached = events.command(0)
raise 'LCF event cache backward read' unless cached.equal?(events.command(0))
raise 'LCF event cache forward reuse' unless events.command(2).equal?(events.command(2))
raise 'LCF event cache bounds' unless events.command(3).nil?
raise 'LCF empty event list' unless LCF::EventList.of(nil).empty? && LCF::EventList.empty.empty?
raise 'LCF shared empty event list' unless LCF::EventList.empty.equal?(LCF::EventList.empty)
built = LCF::EventCommand.build(101, 2, "\xe3\x81\x82", [-2147483648, -1, 0, 2147483647])
raise 'LCF event command build' unless LCF.encode_event_commands([built]) == event_bytes.byteslice(0, 22)
authored_event = { code: 101, indent: 2, string: "\xe3\x81\x82", parameters: [-2147483648, -1, 0, 2147483647] }
raise 'LCF authored event encoding' unless LCF::EventList.of([authored_event]).to_lcf == event_bytes.byteslice(0, 22)

wide_event_bytes = "\x65\x00\x84\x80\x00" + ('x' * 65536) + "\x00\x00\x00\x00\x00"
wide_events = LCF::EventList.new(wide_event_bytes)
raise 'LCF wide event index' unless wide_events.size == 2 && wide_events[1].code == 0 && wide_events[0].string.bytesize == 65536
raise 'LCF wide event round trip' unless LCF.encode_event_commands(wide_events.to_a) == wide_event_bytes

move_bytes = "\x00\x20\x81\x00\x21\x8f\xff\xff\xff\x7f\x22\x02\x82\xa0\x03" \
             "\x23\x04bell\x5a\x6e\x8f\xff\xff\xff\x7f\x00"
moves = LCF.parse_move_commands(move_bytes)
raise 'LCF move count' unless moves.size == 6
raise 'LCF bare move sharing' unless moves[0].equal?(moves[-1]) && moves[0].equal?(LCF.bare_move(0))
raise 'LCF switch move parameters' unless moves[1].command_id == 32 && moves[1].parameter_a == 128 && moves[2].parameter_a == -1
raise 'LCF graphic move CP932' unless moves[3].parameter_string == "\xe3\x81\x82" && moves[3].parameter_a == 3
raise 'LCF sound move parameters' unless moves[4].parameter_string == 'bell' && moves[4].parameter_a == 90 && moves[4].parameter_b == 110 && moves[4].parameter_c == -1
raise 'LCF move byte round trip' unless LCF.encode_move_commands(moves) == move_bytes
raise 'LCF empty move route' unless LCF.parse_move_commands('').empty? && LCF.encode_move_commands([]) == ''
authored_move = { command_id: 35, parameter_string: 'bell', parameter_a: 90, parameter_b: 110, parameter_c: -1 }
raise 'LCF authored move encoding' unless LCF.encode_move_commands([authored_move]) == move_bytes.byteslice(15, 13)
