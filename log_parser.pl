# Webmin Action Log
sub parse_webmin_log {
    my ($user,$script,$action,$type,$object,$params) = @_;
    return unless $type eq 'zfs';
    return html_escape(join(' ', 'ZFS Manager', $action, $object // '', $params->{result} // ''));
}
1;
