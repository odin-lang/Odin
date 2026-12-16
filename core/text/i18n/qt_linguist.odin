package i18n
/*
	A parser for Qt Linguist TS files.

	Copyright 2022 Jeroen van Rijn <nom@duclavier.com>.
	Made available under Odin's license.

	A from-scratch implementation based after the specification found here:
		https://doc.qt.io/qt-5/linguist-ts-file-format.html

	List of contributors:
		Jeroen van Rijn: Initial implementation.
*/
import "base:runtime"
import "core:encoding/xml"
import "core:strings"

TS_XML_Options := xml.Options{
	flags = {
		.Must_Have_Prolog,
		.Must_Have_DocType,
		.Ignore_Unsupported,
		.Decode_SGML_Entities,
	},
	expected_doctype = "TS",
}

parse_qt_linguist_from_bytes :: proc(data: []byte, options := DEFAULT_PARSE_OPTIONS, pluralizer: proc(int) -> int = nil, allocator := context.allocator) -> (translation: ^Translation, err: Error) {
	return parse_qt_linguist(data, false, options, pluralizer, allocator)
}

@(private)
parse_qt_linguist :: proc(data: []byte, may_modify: bool, options: Parse_Options, pluralizer: proc(int) -> int, allocator: runtime.Allocator) -> (translation: ^Translation, err: Error) {
	context.allocator = allocator

	get_str :: proc(val: xml.Value, intern: ^strings.Intern) -> (str: string, err: Error) {
		v, ok := val.(string)
		if ok {
			if intern != nil {
				alloc_err: runtime.Allocator_Error
				if v, alloc_err = strings.intern_get(intern, v); alloc_err != nil {
					return "", .Allocation_Failed
				}
			}
			return v, .None
		}
		return "", .Bad_Str
	}

	get_id :: proc(val: xml.Value) -> (str: xml.Element_ID, err: Error) {
		v, ok := val.(xml.Element_ID)
		if ok {
			return v, .None
		}
		return 0, .Bad_Id
	}

	xml_options := TS_XML_Options
	if may_modify {
		xml_options.flags += {.Input_May_Be_Modified}
	}
	ts, xml_err := xml.parse(data, xml_options)
	defer xml.destroy(ts)

	if xml_err == .Allocation_Failed {
		return nil, .Allocation_Failed
	}
	if xml_err != .None || ts.element_count < 1 || ts.elements[0].ident != "TS" || len(ts.elements[0].value) == 0 {
		return nil, .TS_File_Parse_Error
	}

	// Initalize Translation, interner and optional pluralizer.
	translation = new(Translation)
	if translation == nil {
		return nil, .Allocation_Failed
	}
	translation.pluralize = pluralizer
	strings.intern_init(&translation.intern, allocator, allocator)

	section: ^Section

	for value in ts.elements[0].value {
		if text, is_text := value.(string); is_text && strings.trim_space(text) == "" {
			continue
		}
		child_id := get_id(value) or_return

		// These should be <context>s.
		if ts.elements[child_id].ident != "context" {
			return translation, .TS_File_Expected_Context
		}

		// Find section name.
		section_name_id, section_name_found := xml.find_child_by_ident(ts, child_id, "name")
		if !section_name_found {
			return translation, .TS_File_Expected_Context_Name,
		}

		section_name, _ := strings.intern_get(&translation.intern, "")
		if !options.merge_sections {
			section_name = get_str(ts.elements[section_name_id].value[0], &translation.intern) or_return
		}

		if section_name not_in translation.k_v {
			if _, insert_err := map_insert(&translation.k_v, section_name, Section{}); insert_err != nil {
				return translation, .Allocation_Failed
			}
		}
		section = &translation.k_v[section_name]

		// Find messages in section.
		nth: int
		for {
			message_id := xml.find_child_by_ident(ts, child_id, "message", nth) or_break

			numerus_tag, _ := xml.find_attribute_val_by_key(ts, message_id, "numerus")
			has_plurals := numerus_tag == "yes"

			// We must have a <source> = key
			source_id, source_found := xml.find_child_by_ident(ts, message_id, "source")
			if !source_found {
				return translation, .TS_File_Expected_Source
			}

			// We must have a <translation>
			translation_id, translation_found := xml.find_child_by_ident(ts, message_id, "translation")
			if !translation_found {
				return translation, .TS_File_Expected_Translation
			}

			source := get_str(ts.elements[source_id].value[0], &translation.intern) or_return

			xlat := ""
			if !has_plurals {
				xlat = get_str(ts.elements[translation_id].value[0], &translation.intern) or_return
			}

			if source in section {
				return translation, .Duplicate_Key
			}

			if has_plurals {
				if xlat != "" {
					return translation, .TS_File_Expected_NumerusForm
				}

				num_plurals: int
				for {
					xml.find_child_by_ident(ts, translation_id, "numerusform", num_plurals) or_break
					num_plurals += 1
				}

				if num_plurals < 2 {
					return translation, .TS_File_Expected_NumerusForm
				}
				forms, forms_err := make([]string, num_plurals)
				if forms_err != nil {
					return translation, .Allocation_Failed
				}
				if _, insert_err := map_insert(section, source, forms); insert_err != nil {
					delete(forms)
					return translation, .Allocation_Failed
				}

				num_plurals = 0
				for {
					numerus_id := xml.find_child_by_ident(ts, translation_id, "numerusform", num_plurals) or_break
					numerus := get_str(ts.elements[numerus_id].value[0], &translation.intern) or_return
					section[source][num_plurals] = numerus

					num_plurals += 1
				}
			} else {
				// Single translation
				forms, forms_err := make([]string, 1)
				if forms_err != nil {
					return translation, .Allocation_Failed
				}
				if _, insert_err := map_insert(section, source, forms); insert_err != nil {
					delete(forms)
					return translation, .Allocation_Failed
				}
				section[source][0] = xlat
			}

			nth += 1
		}
	}

	return
}

